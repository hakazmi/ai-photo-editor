import UIKit
import XCTest
@testable import Lumo

/// B8b result delivery: the retry schedule (now, +2 s, +5 s, +15 s), HTTP status handling (non-2xx fails; 403 gets a
/// fresh URL), the per-job in-flight guard, failure reports and the Creations card state.
@MainActor
final class DeliveryTests: XCTestCase {
    /// A scripted downloader: each call takes the next outcome (the last repeats); records the URLs it was given.
    final class Script: @unchecked Sendable {
        enum Outcome { case data(Data), fail(Error), wait }
        private let lock = NSLock()
        private var outcomes: [Outcome]
        private(set) var urls: [URL] = []
        private var gate: CheckedContinuation<Void, Never>?
        init(_ outcomes: [Outcome]) { self.outcomes = outcomes }

        var calls: Int { lock.withLock { urls.count } }
        func open() { lock.withLock { gate }?.resume() }

        var downloader: JobStore.Downloader {
            { [self] url in
                let outcome: Outcome = lock.withLock {
                    urls.append(url)
                    return outcomes.count > 1 ? outcomes.removeFirst() : outcomes[0]
                }
                switch outcome {
                case .data(let data): return data
                case .fail(let error): throw error
                case .wait:
                    await withCheckedContinuation { c in lock.withLock { gate = c } }
                    return Self.jpeg
                }
            }
        }

        static let jpeg: Data = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 50)).jpegData(withCompressionQuality: 0.9) {
            UIColor.systemOrange.setFill(); $0.fill(CGRect(x: 0, y: 0, width: 40, height: 50))
        }
    }

    private var sleeps: [TimeInterval] = []
    private var reports: [DownloadFailure.Reason] = []
    private var online = true

    private func makeStore(_ script: Script, service: ScriptedService = ScriptedService([.queued])) -> (JobStore, UUID) {
        let files = CreationFiles(root: FileManager.default.temporaryDirectory.appendingPathComponent("Delivery-\(UUID())/Creations"))
        let jobs = JobStore(container: CreationStore.makeContainer(inMemory: true), files: files,
                            credits: CreditStore(defaults: nil, purchased: 5), service: service,
                            download: script.downloader, defaults: nil)
        jobs.sleep = { [unowned self] in sleeps.append($0) }
        jobs.isOnline = { [unowned self] in online }
        jobs.onDownloadFailed = { [unowned self] in reports.append($0) }
        let id = jobs.insertForDebug(lookId: "night-flash", gender: .women, status: .ready, before: nil, after: nil, jobId: "job-1")
        jobs.creation(id)?.resultURL = "https://s3.example/result.jpg"
        return (jobs, id)
    }

    // MARK: Retry schedule

    func testRetriesAfter2_5_15SecondsThenRecordsTheFailure() async {
        online = false
        let script = Script([.fail(URLError(.notConnectedToInternet))])
        let (jobs, id) = makeStore(script)
        await jobs.downloadResult(id)
        XCTAssertEqual(script.calls, 4, "now + 3 retries")
        XCTAssertEqual(sleeps, [2, 5, 15])
        XCTAssertEqual(jobs.downloadFailures[id], DownloadFailure(reason: .network(URLError.notConnectedToInternet.rawValue), offline: true))
        XCTAssertEqual(reports.count, 4, "each failed attempt is reported")
        XCTAssertFalse(jobs.downloading.contains(id))
        XCTAssertNil(jobs.creation(id)?.afterPath)
    }

    func testStopsRetryingOnceSaved() async throws {
        let script = Script([.fail(URLError(.timedOut)), .fail(URLError(.networkConnectionLost)), .data(Script.jpeg)])
        let (jobs, id) = makeStore(script)
        await jobs.downloadResult(id)
        XCTAssertEqual(script.calls, 3)
        XCTAssertEqual(sleeps, [2, 5])
        XCTAssertNotNil(jobs.creation(id)?.afterPath)
        XCTAssertNil(jobs.downloadFailures[id])
    }

    // MARK: Status codes

    func testDownloaderTreatsNon2xxAsFailureWithTheStatus() async throws {
        let download = JobStore.downloader(session: StubURLProtocol.session)
        StubURLProtocol.queue = []
        StubURLProtocol.reply = .init(status: 200, body: Script.jpeg)
        let data = try await download(URL(string: "https://s3.example/a.jpg")!)
        XCTAssertEqual(data, Script.jpeg)
        for status in [403, 404, 500] {
            StubURLProtocol.reply = .init(status: status, body: Data("<Error/>".utf8))
            do {
                _ = try await download(URL(string: "https://s3.example/a.jpg")!)
                XCTFail("\(status) must fail")
            } catch {
                XCTAssertEqual(error as? DownloadError, .http(status: status))
            }
        }
    }

    func test403GetsAFreshURLButANetworkErrorDoesNot() async {
        let fresh = URL(string: "https://s3.example/fresh.jpg")!
        let script = Script([.fail(DownloadError.http(status: 403)), .fail(URLError(.timedOut)), .data(Script.jpeg)])
        let (jobs, id) = makeStore(script, service: ScriptedService([.done(resultURL: fresh)]))
        await jobs.downloadResult(id)
        XCTAssertEqual(script.urls.map(\.lastPathComponent), ["result.jpg", "fresh.jpg", "fresh.jpg"])
        XCTAssertEqual(reports, [.http(403), .network(URLError.timedOut.rawValue)])
        XCTAssertEqual(reports.first?.report.status, 403)
        XCTAssertEqual(reports.first?.report.error, "http")
        XCTAssertNotNil(jobs.creation(id)?.afterPath)
    }

    func testRefreshThatSaysExpiredStopsAndFailsAsExpired() async {
        let script = Script([.fail(DownloadError.http(status: 403))])
        let (jobs, id) = makeStore(script, service: ScriptedService([.failed(reason: .expired)]))
        await jobs.downloadResult(id)
        XCTAssertEqual(script.calls, 1)
        XCTAssertEqual(jobs.creation(id)?.failure, .expired)
    }

    // MARK: In-flight guard

    func testNeverTwoDownloadsForOneJob() async throws {
        let script = Script([.wait])
        let (jobs, id) = makeStore(script)
        jobs.ensureDownload(id)
        jobs.ensureDownload(id)
        let second = Task { await jobs.downloadResult(id) }
        await second.value   // returns at once: a round is already running
        for _ in 0..<100 where script.calls == 0 { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(script.calls, 1)
        XCTAssertTrue(jobs.downloading.contains(id))
        script.open()
        for _ in 0..<200 where jobs.downloading.contains(id) { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertNotNil(jobs.creation(id)?.afterPath)
        XCTAssertEqual(script.calls, 1)
    }

    // MARK: Card state

    func testCardStateMapping() {
        let now = Date()
        let creation = Creation(jobId: "j", lookId: "l", lookName: "L", lookKind: .template, gender: .women, createdAt: now,
                                status: .ready, completedAt: now.addingTimeInterval(-3600))
        func state(downloading: Bool = false, failure: DownloadFailure? = nil) -> CreationCard.Delivery? {
            CreationCard.delivery(creation, now: now, downloading: downloading, failure: failure)
        }
        XCTAssertEqual(state(downloading: true), .saving)
        XCTAssertEqual(state(), .saving, "not tried yet: a round starts")
        XCTAssertEqual(state(failure: DownloadFailure(reason: .network(-1009), offline: true)), .connectToSave)
        XCTAssertEqual(state(failure: DownloadFailure(reason: .http(500), offline: false)), .retry)
        XCTAssertEqual(state(downloading: true, failure: DownloadFailure(reason: .http(500), offline: false)), .saving)
        XCTAssertEqual(CreationCard.deliveryLine(.retry, creation: creation, now: now), "Couldn't save · tap to retry")
        XCTAssertEqual(CreationCard.deliveryLine(.saving, creation: creation, now: now), "Saving…")
        XCTAssertTrue(CreationCard.deliveryLine(.connectToSave, creation: creation, now: now).hasPrefix("Ready · connect to save"))
        creation.afterPath = "x/after.jpg"
        XCTAssertNil(state(downloading: true), "saved: no delivery line")
    }
}

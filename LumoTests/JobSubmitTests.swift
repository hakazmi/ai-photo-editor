import SwiftData
import XCTest
@testable import Lumo

/// Submitting through the backend: retries keep the idempotency key, 402 / blocked, pending-job resume, the poll window.
@MainActor
final class JobSubmitTests: XCTestCase {
    private var container: ModelContainer!
    private var files: CreationFiles!
    private var credits: CreditStore!
    private let downloads = FakeDownloads()
    private var now = Date(timeIntervalSince1970: 1_800_000_000)
    private let resultURL = URL(string: "https://results.example/job.jpg")!

    override func setUp() async throws {
        container = CreationStore.makeContainer(inMemory: true)
        files = CreationFiles(root: FileManager.default.temporaryDirectory.appendingPathComponent("JobSubmit-\(UUID().uuidString)/Creations"))
        credits = CreditStore(defaults: nil, purchased: 12)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: files.root.deletingLastPathComponent())
    }

    private func makeStore(_ service: GenerationService,
                           pollInterval: @escaping (TimeInterval) -> TimeInterval? = { _ in 0.01 }) -> JobStore {
        let store = JobStore(container: container, files: files, credits: credits, service: service,
                             pollInterval: pollInterval, download: downloads.downloader,
                             clock: JobStore.Clock { [unowned self] in now })
        store.retryDelay = { _ in 0.01 }
        return store
    }

    private func wait(timeout: TimeInterval = 5, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { try? await Task.sleep(for: .milliseconds(5)) }
    }

    func testNetworkRetryReusesTheIdempotencyKeyAndChargesOnce() async throws {
        let service = ScriptedService([.done(resultURL: resultURL)],
                                      submitErrors: [BackendError.network, BackendError.server(status: 503, code: "unavailable")])
        let store = makeStore(service)
        let balance = credits.balance
        let id = try store.start(lookId: "night-flash", gender: .women, imageData: downloads.data)
        await wait { store.creation(id)?.afterPath != nil }
        let keys = await service.submittedKeys
        XCTAssertEqual(keys.count, 3, "two failed attempts, then success")
        XCTAssertEqual(Set(keys).count, 1, "every attempt sends the same key")
        XCTAssertEqual(keys.first, store.creation(id)?.idempotencyKey)
        XCTAssertEqual(store.creation(id)?.jobId, "job-1")
        XCTAssertEqual(credits.balance, balance - 1, "charged once")
    }

    func testRegenerateMakesANewKey() async throws {
        let store = makeStore(ScriptedService([.queued]))
        let a = try store.start(lookId: "night-flash", gender: .women, imageData: downloads.data)
        let b = try XCTUnwrap(store.regenerate(a))
        let keyA = try XCTUnwrap(store.creation(a)?.idempotencyKey), keyB = try XCTUnwrap(store.creation(b)?.idempotencyKey)
        XCTAssertFalse(keyA.isEmpty)
        XCTAssertNotEqual(keyA, keyB)
    }

    func testInsufficientCreditsAndBlockedFailWithTheirReasonAndRefund() async throws {
        for (error, reason) in [(BackendError.insufficientCredits, FailureReason.noCredits), (.blocked, .unsafeContent)] {
            let store = makeStore(ScriptedService([.queued], submitErrors: [error]))
            let balance = credits.balance
            let id = try store.start(lookId: "night-flash", gender: .women, imageData: downloads.data)
            await wait { store.creation(id)?.status == .failed }
            XCTAssertEqual(store.creation(id)?.failure, reason)
            XCTAssertEqual(credits.balance, balance, "shown spend returned")
        }
    }

    func testFinishCallsOnJobFinished() async throws {
        let store = makeStore(ScriptedService([.running, .done(resultURL: resultURL)]))
        var finished = 0
        store.onJobFinished = { finished += 1 }
        let id = try store.start(lookId: "night-flash", gender: .women, imageData: downloads.data)
        await wait { store.creation(id)?.afterPath != nil && finished == 1 }
        XCTAssertEqual(finished, 1, "credits reconcile after every job")
    }

    func testPendingJobsResumeAfterRelaunch() async throws {
        // Killed before the submit went through (offline): resubmitted from before.jpg with the saved key.
        let first = makeStore(ScriptedService([.queued], submitErrors: Array(repeating: BackendError.network, count: 1000)))
        first.retryDelay = { _ in 10 }
        let unsent = try first.start(lookId: "night-flash", gender: .men, imageData: downloads.data)
        await wait { first.creation(unsent)?.stage == JobStore.offlineStage }
        XCTAssertEqual(first.creation(unsent)?.stage, JobStore.offlineStage, "kept pending while offline")
        let key = try XCTUnwrap(first.creation(unsent)?.idempotencyKey)
        for task in first.pollTasks.values { task.cancel() }
        // Submitted before the kill: polled again (no new submit).
        let submitted = first.insertForDebug(lookId: "night-flash", gender: .women, status: .processing,
                                             createdAt: now.addingTimeInterval(-30), before: downloads.data, after: nil, jobId: "job-77")

        let service = ScriptedService([.running, .done(resultURL: resultURL)])
        let relaunched = makeStore(service)
        relaunched.resumeAfterLaunch()
        await wait { relaunched.creation(unsent)?.afterPath != nil && relaunched.creation(submitted)?.afterPath != nil }
        XCTAssertEqual(relaunched.creation(unsent)?.status, .ready)
        XCTAssertEqual(relaunched.creation(submitted)?.status, .ready)
        let keys = await service.submittedKeys, resumed = await service.resumed
        XCTAssertEqual(keys, [key], "only the unsent job was submitted, with its saved key")
        XCTAssertEqual(resumed, ["job-77"])
    }

    func testPollWindowEndsWithTheJobStillPendingAndForegroundResumes() async throws {
        var checks = 0
        let store = makeStore(ScriptedService([.queued, .queued, .queued, .done(resultURL: resultURL)])) { _ in
            checks += 1
            return checks <= 2 ? 0.01 : nil   // a short window: two checks, then stop
        }
        let id = try store.start(lookId: "night-flash", gender: .women, imageData: downloads.data)
        await wait { store.pollTasks[id] == nil && checks >= 3 }
        XCTAssertTrue(store.creation(id)?.isInProgress == true, "window over: still pending, not failed")
        checks = 0
        store.resumePending()   // return to the foreground
        await wait { store.creation(id)?.afterPath != nil }
        XCTAssertEqual(store.creation(id)?.status, .ready)
    }
}

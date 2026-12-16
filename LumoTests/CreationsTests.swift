import SwiftData
import UIKit
import XCTest
@testable import Lumo

/// Returns a fixed sequence of statuses, one per poll (the last one repeats).
actor ScriptedService: GenerationService {
    private var script: [JobStatus]
    private(set) var resumed: [String] = []
    /// Every submit attempt's idempotency key, in order.
    private(set) var submittedKeys: [String] = []
    /// Errors thrown by the next submit attempts (then it succeeds).
    private var submitErrors: [Error]
    /// Errors thrown by the next status checks (then the script answers).
    private var statusErrors: [Error] = []
    /// Bytes of every submitted photo, in order.
    private(set) var submittedImages: [Data] = []
    func setStatusErrors(_ errors: [Error]) { statusErrors = errors }
    func setSubmitErrors(_ errors: [Error]) { submitErrors = errors }
    private var jobs: [String: String] = [:]

    init(_ script: [JobStatus], submitErrors: [Error] = []) {
        self.script = script
        self.submitErrors = submitErrors
    }

    func submit(_ job: JobSubmission) async throws -> String {
        submittedKeys.append(job.idempotencyKey)
        submittedImages.append(job.image)
        if !submitErrors.isEmpty { throw submitErrors.removeFirst() }
        if let existing = jobs[job.idempotencyKey] { return existing }
        let id = "job-\(jobs.count + 1)"
        jobs[job.idempotencyKey] = id
        return id
    }

    func status(jobId: String) async throws -> JobStatus {
        if !statusErrors.isEmpty { throw statusErrors.removeFirst() }
        return script.count > 1 ? script.removeFirst() : script[0]
    }

    func resume(jobId: String, lookId: String, gender: LookGender, startedAt: Date) async {
        resumed.append(jobId)
    }

    var undeliveredJobs: [UndeliveredJob] = []
    func setUndelivered(_ jobs: [UndeliveredJob]) { undeliveredJobs = jobs }
    func undelivered() async throws -> [UndeliveredJob] { undeliveredJobs }
    private(set) var remoteDeletes: [String] = []
    func deleteRemoteResults(includingActive: Bool) async throws { remoteDeletes.append(includingActive ? "all+active" : "all") }
    func deleteRemoteResult(jobId: String) async throws { remoteDeletes.append(jobId) }
}

/// Download stand-in: fails while `failing`, returns undecodable bytes for the next `corrupt` downloads, counts
/// attempts.
final class FakeDownloads: @unchecked Sendable {
    var failing = false
    var corrupt = 0
    private(set) var attempts = 0
    let data: Data

    init() {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 80), format: format).image { context in
            UIColor.systemPink.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 64, height: 80))
        }
        data = image.jpegData(compressionQuality: 0.9)!
    }

    var downloader: JobStore.Downloader {
        { [self] _ in
            attempts += 1
            if failing { throw URLError(.notConnectedToInternet) }
            if corrupt > 0 { corrupt -= 1; return Data("not an image".utf8) }
            return data
        }
    }
}

@MainActor
final class CreationsTests: XCTestCase {
    private var container: ModelContainer!
    private var files: CreationFiles!
    private var credits: CreditStore!
    private var downloads: FakeDownloads!
    private var clock: JobStore.Clock!
    private var now = Date(timeIntervalSince1970: 1_800_000_000)
    private let resultURL = URL(string: "https://results.example/job.jpg")!

    override func setUp() async throws {
        container = CreationStore.makeContainer(inMemory: true)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("CreationsTests-\(UUID().uuidString)/Creations")
        files = CreationFiles(root: root)
        credits = CreditStore(defaults: nil, purchased: 12)
        downloads = FakeDownloads()
        clock = JobStore.Clock { [unowned self] in now }
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: files.root.deletingLastPathComponent())
    }

    private func makeStore(_ script: [JobStatus]) -> JobStore {
        makeStore(ScriptedService(script))
    }

    private func makeStore(_ service: GenerationService) -> JobStore {
        let store = JobStore(container: container, files: files, credits: credits, service: service,
                             pollInterval: { _ in 0.01 }, download: downloads.downloader, clock: clock,
                             defaults: UserDefaults(suiteName: "CreationsTests-\(UUID())"))
        store.retryDelay = { _ in 0.01 }
        return store
    }

    private var photoData: Data { downloads.data }

    /// Waits until `condition` holds (polling on the main actor).
    private func wait(timeout: TimeInterval = 5, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { try? await Task.sleep(for: .milliseconds(5)) }
    }

    // MARK: Lifecycle

    func testCreateProgressReadyDownloadSetsAfterPath() async throws {
        let store = makeStore([.queued, .running, .running, .done(resultURL: resultURL)])
        let id = try store.start(lookId: "night-flash", gender: .women, imageData: photoData)
        let creation = try XCTUnwrap(store.creation(id))
        XCTAssertEqual(creation.status, .queued)
        XCTAssertEqual(creation.creditsSpent, 1)
        XCTAssertEqual(credits.balance, 11)
        XCTAssertTrue(files.exists(creation.beforePath), "before.jpg saved at start")
        XCTAssertEqual(creation.lookName, CatalogStore.shared.look(id: "night-flash")?.title)

        var sawProcessing = false
        await wait {
            if creation.status == .processing { sawProcessing = true }
            return creation.afterPath != nil
        }
        XCTAssertTrue(sawProcessing)
        XCTAssertEqual(creation.status, .ready)
        XCTAssertEqual(creation.progress, 1)
        XCTAssertFalse(creation.seen)
        XCTAssertTrue(files.exists(creation.afterPath), "after.jpg downloaded")
        XCTAssertEqual(creation.resultURL, resultURL.absoluteString)
        XCTAssertEqual(credits.balance, 11, "no refund on success")
    }

    func testPathsAreRelative() async throws {
        let store = makeStore([.done(resultURL: resultURL)])
        let id = try store.start(lookId: "night-flash", gender: .men, imageData: photoData)
        let creation = try XCTUnwrap(store.creation(id))
        await wait { creation.afterPath != nil }
        XCTAssertEqual(creation.beforePath, "\(id.uuidString)/before.jpg")
        XCTAssertEqual(creation.afterPath, "\(id.uuidString)/after.jpg")
        for path in [creation.beforePath, creation.afterPath].compactMap({ $0 }) {
            XCTAssertFalse(path.hasPrefix("/"))
            XCTAssertFalse(path.contains(files.root.path))
        }
        let values = try files.root.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(values.isExcludedFromBackup, true, "Creations folder is excluded from backup")
    }

    func testDownloadFailureRetriesOnLaunchThenStaysHistoryOnlyAfter3Days() async throws {
        downloads.failing = true
        let store = makeStore([.done(resultURL: resultURL)])
        let retried = try store.start(lookId: "night-flash", gender: .women, imageData: photoData)
        let expired = try store.start(lookId: "night-flash", gender: .women, imageData: photoData)
        await wait { store.creation(retried)?.status == .ready && store.creation(expired)?.status == .ready && downloads.attempts >= 2 }
        XCTAssertNil(store.creation(retried)?.afterPath, "download failed: ready without after.jpg")
        XCTAssertEqual(store.creation(retried)?.status, .ready)

        // Relaunch within 3 days: retried and downloaded.
        downloads.failing = false
        store.creation(expired)?.completedAt = now.addingTimeInterval(-73 * 3600)   // this one is past 3 days
        now = now.addingTimeInterval(3600)
        let attempts = downloads.attempts
        let relaunched = makeStore([.queued])
        relaunched.resumeAfterLaunch()
        await wait { relaunched.creation(retried)?.afterPath != nil }
        XCTAssertTrue(files.exists(relaunched.creation(retried)?.afterPath))
        XCTAssertEqual(downloads.attempts, attempts + 1, "only the one still valid was retried")

        let old = try XCTUnwrap(relaunched.creation(expired))
        XCTAssertNil(old.afterPath, "past 3 days: no retry, history only")
        XCTAssertEqual(old.thumbnail(in: files), .before(try XCTUnwrap(files.url(old.beforePath))))
    }

    func testFailedJobRefundsCredits() async throws {
        for reason in FailureReason.allCases {
            let store = makeStore([.running, .failed(reason: reason)])
            let balance = credits.balance
            let id = try store.start(lookId: "night-flash", gender: .women, imageData: photoData)
            XCTAssertEqual(credits.balance, balance - 1)
            await wait { store.creation(id)?.status == .failed }
            let creation = try XCTUnwrap(store.creation(id))
            XCTAssertEqual(creation.failure, reason)
            if reason.refundsCredit {
                XCTAssertEqual(creation.creditsSpent, 0)
                XCTAssertEqual(credits.balance, balance, "refunded after \(reason)")
            } else {
                XCTAssertEqual(credits.balance, balance - 1, "expired: the result was made, no refund")
            }
        }
    }

    func testBadgeCountsReadyUnseenAndClearsWhenOpened() async throws {
        let store = makeStore([.done(resultURL: resultURL)])
        let a = try store.start(lookId: "night-flash", gender: .women, imageData: photoData)
        let b = try store.start(lookId: "night-flash", gender: .women, imageData: photoData)
        XCTAssertEqual(store.unseenCount, 0, "in progress doesn't count")
        await wait { store.unseenCount == 2 }
        XCTAssertEqual(store.unseenCount, 2)
        store.markSeen(a)
        XCTAssertEqual(store.unseenCount, 1)
        XCTAssertEqual(store.creation(a)?.section, .history)
        XCTAssertEqual(store.creation(b)?.section, .ready)
    }

    /// Save on a Ready card (or Result): saved + seen, so it moves to History and the badge drops by 1.
    func testMarkSavedSetsSeenAndMovesToHistory() throws {
        let store = makeStore([.queued])
        let a = store.insertForDebug(lookId: "night-flash", gender: .women, status: .ready, before: photoData, after: photoData)
        let b = store.insertForDebug(lookId: "night-flash", gender: .women, status: .ready, before: photoData, after: photoData)
        XCTAssertEqual(store.unseenCount, 2)
        store.markSaved(a)
        let saved = try XCTUnwrap(store.creation(a))
        XCTAssertTrue(saved.savedToPhotos)
        XCTAssertTrue(saved.seen)
        XCTAssertEqual(saved.section, .history)
        XCTAssertEqual(store.unseenCount, 1)
        XCTAssertEqual(store.creation(b)?.section, .ready, "other ready cards stay")
        XCTAssertEqual(store.creation(b)?.savedToPhotos, false)
    }

    func testThumbnailFallbackOrder() throws {
        let store = makeStore([.queued])
        let both = store.insertForDebug(lookId: "night-flash", gender: .women, status: .ready, before: photoData, after: photoData)
        let beforeOnly = store.insertForDebug(lookId: "night-flash", gender: .women, status: .ready, before: photoData, after: nil)
        let none = store.insertForDebug(lookId: "night-flash", gender: .women, status: .ready, before: nil, after: nil)
        let c = try XCTUnwrap(store.creation(both))
        XCTAssertEqual(c.thumbnail(in: files), .after(try XCTUnwrap(files.url(c.afterPath))))
        let d = try XCTUnwrap(store.creation(beforeOnly))
        XCTAssertEqual(d.thumbnail(in: files), .before(try XCTUnwrap(files.url(d.beforePath))))
        XCTAssertEqual(store.creation(none)?.thumbnail(in: files), CreationThumbnail.none)
        // after.jpg removed from disk → falls back to before.jpg (no crash).
        try FileManager.default.removeItem(at: try XCTUnwrap(files.url(c.afterPath)))
        XCTAssertEqual(c.thumbnail(in: files), .before(try XCTUnwrap(files.url(c.beforePath))))
    }

    // MARK: Library

    func testDeleteAndUndoRestoresRecordAndFiles() async throws {
        let store = makeStore([.queued])
        store.undoWindow = .seconds(60)
        let id = store.insertForDebug(lookId: "night-flash", gender: .women, status: .ready, before: photoData, after: photoData, saved: true)
        let afterPath = store.creation(id)?.afterPath
        XCTAssertTrue(store.delete(id))
        XCTAssertNil(store.creation(id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.folder(id).path), "folder moved away")

        store.undoDelete(id)
        let restored = try XCTUnwrap(store.creation(id))
        XCTAssertEqual(restored.afterPath, afterPath)
        XCTAssertTrue(restored.savedToPhotos)
        XCTAssertTrue(files.exists(restored.afterPath), "files back")

        // Without Undo the files go when the window ends.
        store.undoWindow = .milliseconds(20)
        XCTAssertTrue(store.delete(id))
        await wait { store.pendingDeletes[id] == nil }
        XCTAssertNil(store.creation(id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.trash.appendingPathComponent(id.uuidString).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.folder(id).path))
    }

    func testInProgressCantBeDeletedAndClearAllKeepsIt() throws {
        let store = makeStore([.queued])
        let running = store.insertForDebug(lookId: "night-flash", gender: .women, status: .processing, before: photoData, after: nil)
        let ready = store.insertForDebug(lookId: "night-flash", gender: .women, status: .ready, before: photoData, after: photoData)
        let failed = store.insertForDebug(lookId: "night-flash", gender: .women, status: .failed, before: photoData, after: nil, failure: .system)
        XCTAssertFalse(store.delete(running))
        store.clearAll()
        XCTAssertNotNil(store.creation(running))
        XCTAssertNil(store.creation(ready))
        XCTAssertNil(store.creation(failed))
        XCTAssertTrue(FileManager.default.fileExists(atPath: files.folder(running).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.folder(ready).path))
    }

    func testOrphanCleanup() throws {
        let store = makeStore([.queued])
        let orphan = UUID()
        try store.files.write(imageData: photoData, id: orphan, name: CreationFiles.beforeName)
        let missing = store.insertForDebug(lookId: "night-flash", gender: .women, status: .ready, before: photoData, after: photoData)
        let nameless = store.insertForDebug(lookId: "x", gender: .women, status: .ready, before: photoData, after: nil, lookName: " ")
        let running = store.insertForDebug(lookId: "night-flash", gender: .women, status: .processing, before: photoData, after: nil)
        for id in [missing, nameless, running] { files.removeFolder(id) }

        store.cleanUp()
        XCTAssertFalse(FileManager.default.fileExists(atPath: files.folder(orphan).path), "orphan folder deleted")
        let kept = try XCTUnwrap(store.creation(missing), "files gone but it has a name: history only")
        XCTAssertNil(kept.beforePath)
        XCTAssertNil(kept.afterPath)
        XCTAssertEqual(kept.thumbnail(in: files), CreationThumbnail.none)
        XCTAssertNil(store.creation(nameless), "no files and no name: deleted")
        XCTAssertNotNil(store.creation(running), "in progress is never removed")
    }

    func testRelaunchResumesAndTimesOutAfter15Minutes() async throws {
        let first = makeStore([.queued])
        let fresh = first.insertForDebug(lookId: "night-flash", gender: .women, status: .processing,
                                         createdAt: now.addingTimeInterval(-60), before: photoData, after: nil)
        let stale = first.insertForDebug(lookId: "night-flash", gender: .women, status: .queued,
                                         createdAt: now.addingTimeInterval(-16 * 60), before: photoData, after: nil,
                                         jobId: "")
        let balance = credits.balance

        let relaunched = makeStore([.running, .done(resultURL: resultURL)])
        relaunched.resumeAfterLaunch()
        XCTAssertEqual(relaunched.creation(stale)?.status, .failed, "never submitted and older than 15 min: failed")
        XCTAssertEqual(relaunched.creation(stale)?.failure, .system)
        XCTAssertEqual(credits.balance, balance + 1, "and refunded")

        await wait { relaunched.creation(fresh)?.afterPath != nil }
        XCTAssertEqual(relaunched.creation(fresh)?.status, .ready, "resumed polling finished it")
        XCTAssertTrue(files.exists(relaunched.creation(fresh)?.afterPath))
    }

    func testRegenerateUsesSameLookAndBeforePhoto() async throws {
        let store = makeStore([.queued])
        let original = store.insertForDebug(lookId: "night-flash", gender: .men, status: .failed, before: photoData, after: nil, failure: .system)
        let balance = credits.balance
        let retry = try XCTUnwrap(store.regenerate(original))
        let creation = try XCTUnwrap(store.creation(retry))
        XCTAssertEqual(creation.lookId, "night-flash")
        XCTAssertEqual(creation.gender, .men)
        XCTAssertTrue(files.exists(creation.beforePath))
        XCTAssertEqual(credits.balance, balance - 1)
    }

    func testRelativeDates() {
        let now = Date()
        XCTAssertEqual(RelativeDate.short(now.addingTimeInterval(-20), now: now), "Just now")
        XCTAssertEqual(RelativeDate.short(now.addingTimeInterval(-5 * 60), now: now), "5m ago")
        XCTAssertEqual(RelativeDate.short(now.addingTimeInterval(-2 * 3600 - 100), now: now), "2h ago")
        XCTAssertEqual(RelativeDate.short(now.addingTimeInterval(-3 * 86_400), now: now), "3d ago")
    }
}

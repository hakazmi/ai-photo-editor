import SwiftData
import XCTest
@testable import Lumo

/// A fake server with a running limit: submits beyond it answer 429 `too_many_active_jobs`; jobs stay running until
/// the test finishes them.
actor SlotService: GenerationService {
    let slots: Int
    private var jobsByKey: [String: String] = [:]
    private var running: Set<String> = []
    private var finished: [String: JobStatus] = [:]
    /// Accepted submissions' keys, in order.
    private(set) var acceptedKeys: [String] = []
    /// Every submit attempt's key (accepted or refused), in order.
    private(set) var attemptedKeys: [String] = []
    /// Errors for the next submit attempts that get a slot (then it succeeds).
    private var nextErrors: [Error] = []

    init(slots: Int = 3) { self.slots = slots }

    func setNextErrors(_ errors: [Error]) { nextErrors = errors }

    func submit(_ job: JobSubmission) async throws -> String {
        attemptedKeys.append(job.idempotencyKey)
        if let existing = jobsByKey[job.idempotencyKey] { return existing }
        guard running.count < slots else { throw BackendError.rateLimited(code: "too_many_active_jobs") }
        if !nextErrors.isEmpty { throw nextErrors.removeFirst() }
        let id = "job-\(jobsByKey.count + 1)"
        jobsByKey[job.idempotencyKey] = id
        running.insert(id)
        acceptedKeys.append(job.idempotencyKey)
        return id
    }

    func status(jobId: String) async throws -> JobStatus { finished[jobId] ?? .running }

    /// Ends a running job (frees its slot).
    func finish(_ jobId: String, _ status: JobStatus) {
        running.remove(jobId)
        finished[jobId] = status
    }

    func job(forKey key: String) -> String? { jobsByKey[key] }
}

@MainActor
final class JobQueueTests: XCTestCase {
    private var container: ModelContainer!
    private var files: CreationFiles!
    private var credits: CreditStore!
    private let downloads = FakeDownloads()
    private let resultURL = URL(string: "https://results.example/job.jpg")!

    override func setUp() async throws {
        container = CreationStore.makeContainer(inMemory: true)
        files = CreationFiles(root: FileManager.default.temporaryDirectory.appendingPathComponent("JobQueue-\(UUID().uuidString)/Creations"))
        credits = CreditStore(defaults: nil, purchased: 30)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: files.root.deletingLastPathComponent())
    }

    private func makeStore(_ service: GenerationService) -> JobStore {
        let store = JobStore(container: container, files: files, credits: credits, service: service,
                             pollInterval: { _ in 0.01 }, download: downloads.downloader)
        store.retryDelay = { _ in 0.01 }
        return store
    }

    private func wait(timeout: TimeInterval = 5, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { try? await Task.sleep(for: .milliseconds(5)) }
    }

    private func start(_ store: JobStore, _ count: Int) throws -> [UUID] {
        try (0..<count).map { _ in try store.start(lookId: "night-flash", gender: .women, imageData: downloads.data) }
    }

    private func key(_ store: JobStore, _ id: UUID) -> String { store.creation(id)?.idempotencyKey ?? "" }

    func testFourthLookWaitsUnchargedInsteadOfFailing() async throws {
        let service = SlotService()
        let store = makeStore(service)
        let balance = credits.balance
        let ids = try start(store, 4)
        await wait { store.creation(ids[3])?.isWaitingForSlot == true && store.runningCount == 3 }
        let fourth = try XCTUnwrap(store.creation(ids[3]))
        XCTAssertTrue(fourth.isWaitingForSlot)
        XCTAssertEqual(fourth.status, .queued, "still in progress, not failed")
        XCTAssertNil(fourth.failure)
        XCTAssertEqual(fourth.stage, JobStore.waitingStage)
        XCTAssertEqual(fourth.creditsSpent, 0)
        XCTAssertEqual(credits.balance, balance - 3, "only the three running looks are charged")
    }

    func testLaterLooksJoinTheQueueWithoutSubmitting() async throws {
        let service = SlotService()
        let store = makeStore(service)
        let ids = try start(store, 4)
        await wait { store.waitingCount == 1 }
        let fifth = try XCTUnwrap(try start(store, 1).first)
        XCTAssertTrue(try XCTUnwrap(store.creation(fifth)).isWaitingForSlot, "waits behind the 4th at once")
        let attempts = await service.attemptedKeys
        XCTAssertFalse(attempts.contains(key(store, fifth)), "no upload while others wait")
        XCTAssertEqual(store.waitingCreations.map(\.id), [ids[3], fifth], "oldest first")
    }

    func testFinishedLookSubmitsTheOldestWaitingWithItsSameKey() async throws {
        let service = SlotService()
        let store = makeStore(service)
        let ids = try start(store, 3)
        await wait { store.runningCount == 3 }
        let waiting = try start(store, 3)   // 4th refused by the server, 5th and 6th queue behind it
        await wait { store.waitingCount == 3 }
        let keys = waiting.map { key(store, $0) }
        let balance = credits.balance

        let first = try XCTUnwrap(store.creation(ids[0])?.jobId)
        await service.finish(first, .done(resultURL: resultURL))
        await wait { store.creation(waiting[0])?.jobId.isEmpty == false }
        var accepted = await service.acceptedKeys
        XCTAssertEqual(accepted.last, keys[0], "the oldest waiting look goes first, with its own key")
        XCTAssertEqual(store.waitingCreations.map(\.id), [waiting[1], waiting[2]], "the rest keep their order")
        XCTAssertEqual(credits.balance, balance - 1, "charged when actually submitted")

        let second = try XCTUnwrap(store.creation(ids[1])?.jobId)
        await service.finish(second, .failed(reason: .system))   // a failed look frees its slot too
        await wait { store.creation(waiting[1])?.jobId.isEmpty == false }
        accepted = await service.acceptedKeys
        XCTAssertEqual(accepted.suffix(2), [keys[0], keys[1]])
        XCTAssertEqual(store.waitingCreations.map(\.id), [waiting[2]])
    }

    func testQueueSurvivesRelaunchAndResumesInOrder() async throws {
        let service = SlotService()
        let first = makeStore(service)
        let ids = try start(first, 5)
        await wait { first.waitingCount == 2 && first.runningCount == 3 }
        for id in ids.prefix(3) { first.pollTasks[id]?.cancel() }

        // Relaunch: a new store on the same container; two jobs finished meanwhile.
        for id in ids.prefix(2) { await service.finish(try XCTUnwrap(first.creation(id)?.jobId), .done(resultURL: resultURL)) }
        let store = makeStore(service)
        XCTAssertEqual(store.waitingCreations.map(\.id), [ids[3], ids[4]], "the queue is stored")
        store.resumePending()
        await wait { ids.suffix(2).allSatisfy { store.creation($0)?.jobId.isEmpty == false } }
        let accepted = await service.acceptedKeys
        XCTAssertEqual(Array(accepted.suffix(2)), [key(store, ids[3]), key(store, ids[4])], "submitted oldest first")
    }

    func testQueueIsCappedAtTen() async throws {
        let store = makeStore(SlotService())
        _ = try start(store, 4)
        await wait { store.waitingCount == 1 }
        _ = try start(store, JobStore.maxWaiting - 1)
        XCTAssertEqual(store.waitingCount, JobStore.maxWaiting)
        let count = store.creations.count
        XCTAssertThrowsError(try store.start(lookId: "night-flash", gender: .women, imageData: downloads.data)) {
            XCTAssertEqual($0 as? GenerationError, .queueFull)
        }
        XCTAssertEqual(store.creations.count, count, "not added")
    }

    func testCancelWaitingRemovesItUncharged() async throws {
        let store = makeStore(SlotService())
        let ids = try start(store, 4)
        await wait { store.waitingCount == 1 }
        let balance = credits.balance
        store.cancelWaiting(ids[3])
        XCTAssertNil(store.creation(ids[3]))
        XCTAssertFalse(files.exists("\(ids[3].uuidString)/before.jpg"))
        XCTAssertEqual(credits.balance, balance)
    }

    func testLaterSubmitFailureKeepsItsOwnReason() async throws {
        let service = SlotService()
        let store = makeStore(service)
        let ids = try start(store, 4)
        await wait { store.waitingCount == 1 && store.runningCount == 3 }
        await service.setNextErrors([BackendError.insufficientCredits])
        await service.finish(try XCTUnwrap(store.creation(ids[0])?.jobId), .done(resultURL: resultURL))
        await wait { store.creation(ids[3])?.status == .failed }
        XCTAssertEqual(store.creation(ids[3])?.failure, .noCredits)
        XCTAssertEqual(FailureReason.noCredits.cardLine, "Not enough credits")
        XCTAssertEqual(FailureReason.unsafeContent.cardLine, "Blocked by safety filter · credit refunded")
    }
}

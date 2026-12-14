import Foundation

/// Fake backend: each job is queued for `queuedDuration`, running for `runningDuration`, then done
/// with the look's bundled AFTER sample for that gender (or failed with `failure`, if set).
actor MockGenerationService: GenerationService {
    private struct Entry {
        let lookId: String
        let gender: LookGender
        let startedAt: Date
        var failure: FailureReason?
    }

    let queuedDuration: TimeInterval
    let runningDuration: TimeInterval
    /// Every job fails with this reason when set (`-mockFail <reason>` in DEBUG builds).
    let failure: FailureReason?
    /// The next started job fails (`-failNextJob` in DEBUG builds); later ones don't.
    private var failNextJob: Bool
    private let resultURL: @Sendable (String, LookGender) -> URL?
    private var entries: [UUID: Entry] = [:]
    /// Every `deleteRemoteResults` call, in order (tests).
    private(set) var deletedRemoteJobIds: [[UUID]] = []

    init(
        queuedDuration: TimeInterval = 1,
        runningDuration: TimeInterval = 6,
        failure: FailureReason? = nil,
        failNextJob: Bool = false,
        resultURL: @escaping @Sendable (String, LookGender) -> URL? = MockGenerationService.bundledAfterURL
    ) {
        self.queuedDuration = queuedDuration
        self.runningDuration = runningDuration
        self.failure = failure
        self.failNextJob = failNextJob
        self.resultURL = resultURL
    }

    func start(jobId: UUID, lookId: String, gender: LookGender, image: Data) async throws {
        entries[jobId] = Entry(lookId: lookId, gender: gender, startedAt: Date(), failure: failNextJob ? .system : failure)
        failNextJob = false
    }

    func resume(jobId: UUID, lookId: String, gender: LookGender, startedAt: Date) async {
        if entries[jobId] == nil { entries[jobId] = Entry(lookId: lookId, gender: gender, startedAt: startedAt, failure: failure) }
    }

    /// No-op: the mock stores nothing online; records the call.
    func deleteRemoteResults(jobIds: [UUID]) async throws {
        deletedRemoteJobIds.append(jobIds)
    }

    func status(jobId: UUID) async throws -> JobStatus {
        guard let entry = entries[jobId] else { throw GenerationError.unknownJob }
        let elapsed = Date().timeIntervalSince(entry.startedAt)
        if elapsed < queuedDuration { return .queued }
        if elapsed < queuedDuration + runningDuration { return .running }
        if let failure = entry.failure { return .failed(reason: failure) }
        guard let url = resultURL(entry.lookId, entry.gender) else { return .failed(reason: .system) }
        return .done(resultURL: url)
    }

    /// File URL of the look's bundled AFTER sample for `gender`.
    @Sendable static func bundledAfterURL(lookId: String, gender: LookGender) -> URL? {
        guard let look = CatalogStore.shared.look(id: lookId) else { return nil }
        let name = LookImageLoader.imageName(look, gender, .after)
        return name.isEmpty ? nil : Bundle.main.url(forResource: name, withExtension: "jpg")
    }
}

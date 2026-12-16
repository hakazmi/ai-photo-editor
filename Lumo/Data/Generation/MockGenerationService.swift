import Foundation

/// Fake backend: each job is queued for `queuedDuration`, running for `runningDuration`, then done
/// with the look's bundled AFTER sample for that gender (or failed with `failure`, if set).
actor MockGenerationService: GenerationService {
    private struct Entry {
        let lookId: String
        let gender: LookGender
        let startedAt: Date
        var failure: FailureReason?
        /// `echoInput`: the submitted photo, written to a temp file, is the result.
        var echoURL: URL? = nil
    }

    let queuedDuration: TimeInterval
    let runningDuration: TimeInterval
    /// Every job fails with this reason when set (`-mockFail <reason>` in DEBUG builds).
    let failure: FailureReason?
    /// The next started job fails (`-failNextJob` in DEBUG builds); later ones don't.
    private var failNextJob: Bool
    /// The result is the uploaded photo itself, like the backend's fake provider (`-mockEchoPhoto`; UI tests with
    /// tall photos).
    let echoInput: Bool
    private let resultURL: @Sendable (String, LookGender) -> URL?
    private var keys: [String: String] = [:]
    private var entries: [String: Entry] = [:]
    /// Every remote delete, in order (tests): "all", "all+active" or a job id.
    private(set) var remoteDeletes: [String] = []

    init(
        queuedDuration: TimeInterval = 1,
        runningDuration: TimeInterval = 6,
        failure: FailureReason? = nil,
        failNextJob: Bool = false,
        echoInput: Bool = false,
        resultURL: @escaping @Sendable (String, LookGender) -> URL? = MockGenerationService.bundledAfterURL
    ) {
        self.queuedDuration = queuedDuration
        self.runningDuration = runningDuration
        self.failure = failure
        self.failNextJob = failNextJob
        self.echoInput = echoInput
        self.resultURL = resultURL
    }

    func submit(_ job: JobSubmission) async throws -> String {
        if let existing = keys[job.idempotencyKey] { return existing }   // same key → same job
        let jobId = UUID().uuidString
        keys[job.idempotencyKey] = jobId
        var echoURL: URL?
        if echoInput {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("mock-result-\(jobId).jpg")
            if (try? job.image.write(to: url)) != nil { echoURL = url }
        }
        entries[jobId] = Entry(lookId: job.lookId, gender: job.gender, startedAt: Date(),
                               failure: failNextJob ? .system : failure, echoURL: echoURL)
        failNextJob = false
        return jobId
    }

    func resume(jobId: String, lookId: String, gender: LookGender, startedAt: Date) async {
        if entries[jobId] == nil { entries[jobId] = Entry(lookId: lookId, gender: gender, startedAt: startedAt, failure: failure) }
    }

    /// No-op: the mock stores nothing online; records the call.
    func deleteRemoteResults(includingActive: Bool) async throws {
        remoteDeletes.append(includingActive ? "all+active" : "all")
    }

    func deleteRemoteResult(jobId: String) async throws {
        remoteDeletes.append(jobId)
    }

    func status(jobId: String) async throws -> JobStatus {
        guard let entry = entries[jobId] else { throw GenerationError.unknownJob }
        let elapsed = Date().timeIntervalSince(entry.startedAt)
        if elapsed < queuedDuration { return .queued }
        if elapsed < queuedDuration + runningDuration { return .running }
        if let failure = entry.failure { return .failed(reason: failure) }
        guard let url = entry.echoURL ?? resultURL(entry.lookId, entry.gender) else { return .failed(reason: .system) }
        return .done(resultURL: url)
    }

    /// File URL of the look's bundled AFTER sample for `gender`.
    @Sendable static func bundledAfterURL(lookId: String, gender: LookGender) -> URL? {
        guard let look = CatalogStore.shared.look(id: lookId) else { return nil }
        let name = LookImageLoader.imageName(look, gender, .after)
        return name.isEmpty ? nil : Bundle.main.url(forResource: name, withExtension: "jpg")
    }
}

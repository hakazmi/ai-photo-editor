import Foundation

/// Why a generation failed, with the user-facing copy for each case (credits are always returned).
enum FailureReason: String, Codable, CaseIterable, Hashable, Sendable {
    case noFace, unsafeContent, system
    /// The server refused the job (402): nothing was spent. The generating screen opens the credit packs / paywall.
    case noCredits

    var title: String {
        switch self {
        case .noFace: "We couldn't find a face"
        case .unsafeContent: "We can't create this one"
        case .system: "Something went wrong"
        case .noCredits: "You're out of credits"
        }
    }

    /// Short explanation (failure screen, Creations rows, VoiceOver).
    var message: String {
        switch self {
        case .noFace: "Try a clear, front-facing photo of one person. Your credits were returned."
        case .unsafeContent: "We couldn't make this look from this photo. Your credits were returned."
        case .system: "Your credits were returned."
        case .noCredits: "Get more credits to create this look."
        }
    }

    /// The backend's `error_code` for a failed job.
    init(backendCode: String?) {
        switch backendCode {
        case "blocked": self = .unsafeContent
        case "no_face": self = .noFace
        default: self = .system
        }
    }
}

/// Server-side state of one generation job.
enum JobStatus: Hashable, Sendable {
    case queued
    case running
    case done(resultURL: URL)
    case failed(reason: FailureReason)

    /// Still waiting for a result.
    var isActive: Bool {
        switch self {
        case .queued, .running: true
        case .done, .failed: false
        }
    }
}

/// What a new job needs. `idempotencyKey` is made once per generation and saved with the pending job, so a retry
/// (network loss, relaunch) returns the same job and never charges twice.
struct JobSubmission: Sendable {
    let lookId: String
    let gender: LookGender
    /// The prepared JPEG (≤ 2048 px long side, q0.85, no metadata).
    let image: Data
    let idempotencyKey: String
}

/// The generation backend: `LiveGenerationService` (upload + job API) or `MockGenerationService` (UI tests, previews).
protocol GenerationService: Sendable {
    /// Uploads the photo and creates the job; returns the backend's job id. Throws `BackendError`
    /// (`.insufficientCredits`, transient `.network` → retry later with the same key).
    func submit(_ job: JobSubmission) async throws -> String
    /// Current state of a submitted job.
    func status(jobId: String) async throws -> JobStatus
    /// Picks a job up again after an app relaunch (the real backend knows its jobs; the mock re-registers it).
    func resume(jobId: String, lookId: String, gender: LookGender, startedAt: Date) async
    /// Deletes the results the backend still stores for these jobs (Clear all history, Delete my data).
    func deleteRemoteResults(jobIds: [String]) async throws
}

extension GenerationService {
    func resume(jobId: String, lookId: String, gender: LookGender, startedAt: Date) async {}
}

enum GenerationError: Error, Equatable {
    case unknownJob
}

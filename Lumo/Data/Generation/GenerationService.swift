import Foundation

/// Why a generation failed, with the user-facing copy for each case. Credits come back for every reason except
/// `.expired` (the result was made; it just wasn't downloaded within 3 days).
enum FailureReason: String, Codable, CaseIterable, Hashable, Sendable {
    /// From the ON-DEVICE face check (`FaceCheck`); the server never sends `no_face` today.
    case noFace, unsafeContent, system
    /// The server refused the job (402): nothing was spent. The generating screen opens the credit packs / paywall.
    case noCredits
    /// 429 (`too_many_active_jobs`): nothing was spent; try again in a moment.
    case busy
    /// The result was deleted after 3 days before it reached this phone (no refund).
    case expired

    var title: String {
        switch self {
        case .noFace: "We couldn't find a face"
        case .unsafeContent: "We can't create this one"
        case .system: "Something went wrong"
        case .noCredits: "You're out of credits"
        case .busy: "Too many looks in progress"
        case .expired: "This result expired"
        }
    }

    /// Short explanation (failure screen, Creations rows, VoiceOver).
    var message: String {
        switch self {
        case .noFace: "Try a clear, front-facing photo of one person. Your credits were returned."
        case .unsafeContent: "We couldn't make this look from this photo. Your credits were returned."
        case .system: "Your credits were returned."
        case .noCredits: "Get more credits to create this look."
        case .busy: "You have too many looks in progress. Try again in a moment."
        case .expired: "This result expired after \(AppConfig.retentionText) and can't be downloaded."
        }
    }

    /// The Creations card's line after the day: the specific reason, and the refund when a credit was taken.
    var cardLine: String {
        switch self {
        case .noFace: "No face found · credit refunded"
        case .unsafeContent: "Blocked by safety filter · credit refunded"
        case .system: "Failed · credit refunded"
        case .noCredits: "Not enough credits"
        case .busy: "Too many looks in progress"
        case .expired: message
        }
    }

    /// Whether the credit is given back (locally; the server's balance wins on the next `/v1/me`).
    var refundsCredit: Bool { self != .expired }

    /// The backend's `error_code` for a failed job (`no_face` is kept for the on-device check's mapping).
    init(backendCode: String?) {
        switch backendCode {
        case "blocked": self = .unsafeContent
        case "no_face": self = .noFace
        case "expired": self = .expired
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
    /// The prepared JPEG (≤ 2048 px long side, q0.92, no metadata).
    let image: Data
    let idempotencyKey: String
}

/// A finished job whose result is still on the server (`GET /v1/jobs/undelivered`), with a fresh URL.
struct UndeliveredJob: Hashable, Sendable {
    let jobId: String
    let lookId: String
    let finishedAt: Date?
    let resultURL: URL
}

/// The generation backend: `LiveGenerationService` (upload + job API) or `MockGenerationService` (UI tests, previews).
protocol GenerationService: Sendable {
    /// Uploads the photo (always a new upload) and creates the job; returns the backend's job id. Throws
    /// `BackendError` (`.insufficientCredits`, `.rateLimited`, transient `.network` → retry with the same key).
    func submit(_ job: JobSubmission) async throws -> String
    /// Current state of a submitted job.
    func status(jobId: String) async throws -> JobStatus
    /// Picks a job up again after an app relaunch (the real backend knows its jobs; the mock re-registers it).
    func resume(jobId: String, lookId: String, gender: LookGender, startedAt: Date) async
    /// Finished jobs of the last 3 days whose result is still on the server (reinstall, new phone, app killed).
    func undelivered() async throws -> [UndeliveredJob]
    /// Clear all (`includingActive` false) / Delete my data (true): the server copies go.
    func deleteRemoteResults(includingActive: Bool) async throws
    /// One deleted creation: its result object on the server goes, if it still exists.
    func deleteRemoteResult(jobId: String) async throws
}

extension GenerationService {
    func resume(jobId: String, lookId: String, gender: LookGender, startedAt: Date) async {}
    func undelivered() async throws -> [UndeliveredJob] { [] }
    func deleteRemoteResults(includingActive: Bool) async throws {}
    func deleteRemoteResult(jobId: String) async throws {}
}

enum GenerationError: Error, Equatable {
    case unknownJob
    /// The original photo couldn't be saved on the phone: nothing is started (Regenerate needs it).
    case photoNotSaved
    /// `JobStore.maxWaiting` looks already wait for a free slot: nothing is started.
    case queueFull
}

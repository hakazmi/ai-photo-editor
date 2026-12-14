import Foundation

/// Why a generation failed, with the user-facing copy for each case.
enum FailureReason: String, Codable, CaseIterable, Hashable, Sendable {
    case noFace, unsafeContent, system

    var title: String {
        switch self {
        case .noFace: "We couldn't find a face"
        case .unsafeContent: "We can't create this one"
        case .system: "Something went wrong"
        }
    }

    /// Short explanation (Creations rows, VoiceOver).
    var message: String {
        switch self {
        case .noFace: "Try a clear, front-facing photo of one person."
        case .unsafeContent: "This photo can't be used for this look."
        case .system: "Please try again in a moment."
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

/// The generation backend. The real one (later) uploads the photo and polls a job API;
/// `MockGenerationService` stands in for it until then.
protocol GenerationService: Sendable {
    /// Submits a job. `image` is the prepared JPEG (≤1536px long side, no metadata).
    func start(jobId: UUID, lookId: String, gender: LookGender, image: Data) async throws
    /// Current state of a job started with `start`.
    func status(jobId: UUID) async throws -> JobStatus
    /// Picks a job up again after an app relaunch (the real backend knows its jobs; the mock re-registers it).
    func resume(jobId: UUID, lookId: String, gender: LookGender, startedAt: Date) async
    /// Deletes the results the backend still stores for these jobs (Clear all history, Delete my data).
    func deleteRemoteResults(jobIds: [UUID]) async throws
}

extension GenerationService {
    func resume(jobId: UUID, lookId: String, gender: LookGender, startedAt: Date) async {}
}

enum GenerationError: Error, Equatable {
    case unknownJob
}

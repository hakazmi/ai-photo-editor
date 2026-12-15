import Foundation

/// Generation through the Lumo backend: `POST /v1/uploads` → PUT the JPEG → `POST /v1/jobs` (idempotent by the
/// creation's key) → `GET /v1/jobs/{id}`. Results stay online for a day; there is no remote delete yet.
struct LiveGenerationService: GenerationService {
    let backend: BackendService

    func submit(_ job: JobSubmission) async throws -> String {
        // A retry after a lost response uploads again but sends the same idempotency key: the server returns the
        // job it already created (no second charge).
        let ticket = try await backend.createUpload(contentLength: job.image.count)
        try await backend.upload(job.image, to: ticket)
        let created = try await backend.createJob(lookId: job.lookId, gender: job.gender, inputKey: ticket.key,
                                                  idempotencyKey: job.idempotencyKey)
        return created.jobId
    }

    func status(jobId: String) async throws -> JobStatus {
        Self.map(try await backend.job(jobId))
    }

    /// Results expire on the server after a day; nothing to delete from the app yet.
    func deleteRemoteResults(jobIds: [String]) async throws {}

    static func map(_ state: JobState) -> JobStatus {
        switch state.status {
        case "queued": return .queued
        case "processing": return .running
        case "done":
            guard let url = state.resultUrl.flatMap(URL.init(string:)) else { return .failed(reason: .system) }
            return .done(resultURL: url)
        default: return .failed(reason: FailureReason(backendCode: state.errorCode))
        }
    }
}

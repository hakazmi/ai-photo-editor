import Foundation

/// Generation through the Lumo backend: `POST /v1/uploads` → PUT the JPEG → `POST /v1/jobs` (idempotent by the
/// creation's key) → `GET /v1/jobs/{id}`. Results stay on the server for 3 days (nothing is deleted on download);
/// `GET /v1/jobs/undelivered` recovers them; `DELETE /v1/results` / `/v1/jobs/{id}/result` delete them early.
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

    func undelivered() async throws -> [UndeliveredJob] {
        try await backend.undeliveredJobs().compactMap { state in
            guard state.status == "done", let url = state.resultUrl.flatMap(URL.init(string:)) else { return nil }
            return UndeliveredJob(jobId: state.jobId, lookId: state.lookId ?? "", finishedAt: state.finished,
                                  resultURL: url)
        }
    }

    func deleteRemoteResults(includingActive: Bool) async throws {
        try await backend.deleteResults(includeActive: includingActive)
    }

    func deleteRemoteResult(jobId: String) async throws {
        try await backend.deleteJobResult(jobId)
    }

    static func map(_ state: JobState) -> JobStatus {
        switch state.status {
        case "queued": return .queued
        case "processing": return .running
        case "done":
            guard let url = state.resultUrl.flatMap(URL.init(string:)) else { return .failed(reason: .system) }
            return .done(resultURL: url)
        case "expired": return .failed(reason: .expired)
        default: return .failed(reason: FailureReason(backendCode: state.errorCode))
        }
    }
}

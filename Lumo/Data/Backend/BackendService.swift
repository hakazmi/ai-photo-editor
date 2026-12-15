import Foundation

/// The Lumo backend as the app uses it. `LiveBackend` talks to the staging/prod API; tests use fakes.
/// Generation, credits and (mock) purchases go through it when the live backend is on.
protocol BackendService: Sendable {
    func me() async throws -> MeResponse
    /// A presigned PUT for the next upload.
    func createUpload(contentLength: Int?) async throws -> UploadTicket
    /// PUTs the JPEG to the presigned URL.
    func upload(_ data: Data, to ticket: UploadTicket) async throws
    func createJob(lookId: String, gender: LookGender, inputKey: String, idempotencyKey: String) async throws -> JobCreated
    func job(_ id: String) async throws -> JobState
    func deleteAccount() async throws
    /// Dev endpoints (TestMode): stand in for purchases until payments.
    func devSetCredits(purchased: Int?, daily: Int?, starterPackUsed: Bool?) async throws -> MeResponse
    func devSetTier(_ tier: String, days: Int) async throws -> MeResponse
}

/// `GET /v1/me`.
struct MeResponse: Codable, Equatable, Sendable {
    var userId: String
    var isGuest: Bool
    var tier: String
    var tierExpiresAt: String?
    var dailyCredits: Int
    var purchasedCredits: Int
    var totalCredits: Int
    var starterPackEligible: Bool

    /// The plan, when the tier is plus/gold (renews at the expiry).
    var plan: ActivePlan? {
        guard let tier = PlanTier(rawValue: tier) else { return nil }
        let expiry = tierExpiresAt.flatMap(Self.parseDate) ?? Date().addingTimeInterval(7 * 86_400)
        return ActivePlan(tier: tier, renewsAt: expiry)
    }

    static func parseDate(_ string: String) -> Date? {
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: string) ?? ISO8601DateFormatter().date(from: string)
    }
}

/// `POST /v1/uploads`.
struct UploadTicket: Codable, Equatable, Sendable {
    var uploadUrl: String
    var method: String
    var headers: [String: String]
    var key: String
}

/// `POST /v1/jobs`.
struct JobCreated: Codable, Equatable, Sendable {
    var jobId: String
    var status: String
    var created: Bool?
}

/// `GET /v1/jobs/{id}`.
struct JobState: Codable, Equatable, Sendable {
    var jobId: String
    var status: String
    var errorCode: String?
    var resultUrl: String?
}

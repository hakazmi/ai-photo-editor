import Foundation

/// The Lumo backend as the app uses it. `LiveBackend` talks to the staging/prod API; tests use fakes.
/// Generation, credits and (mock) purchases go through it when the live backend is on.
protocol BackendService: Sendable {
    func me() async throws -> MeResponse
    /// `GET /v1/looks` (public): ids, kinds, genders available, cost.
    func looks() async throws -> [CatalogLookInfo]
    /// A presigned PUT for the next upload.
    func createUpload(contentLength: Int?) async throws -> UploadTicket
    /// PUTs the JPEG to the presigned URL.
    func upload(_ data: Data, to ticket: UploadTicket) async throws
    func createJob(lookId: String, gender: LookGender, inputKey: String, idempotencyKey: String) async throws -> JobCreated
    func job(_ id: String) async throws -> JobState
    /// `GET /v1/jobs/undelivered`: finished jobs of the last 3 days whose result still exists (fresh URLs).
    func undeliveredJobs() async throws -> [JobState]
    /// `DELETE /v1/results`: the server copies (results + inputs); finished jobs stop being undelivered.
    /// `includeActive` (Delete my data) also stops running jobs (refunded).
    func deleteResults(includeActive: Bool) async throws
    /// `DELETE /v1/jobs/{id}/result`: one deleted creation's result object, if it still exists.
    func deleteJobResult(_ jobId: String) async throws
    /// `PUT /v1/me/consent` / `DELETE /v1/me/consent`: the AI consent (version + time on the profile).
    func setConsent(version: Int) async throws -> MeResponse
    func withdrawConsent() async throws -> MeResponse
    /// `POST /v1/events/session-replaced`: the app replaced its session (counted in the backend log, nothing stored).
    func reportSessionReplaced(reason: String) async throws
    /// `POST /v1/events/download-failed`: one failed result download (status code / error type only).
    func reportDownloadFailed(status: Int?, error: String) async throws
    func deleteAccount() async throws
    /// Dev endpoints (TestMode): stand in for purchases until payments.
    func devSetCredits(purchased: Int?, daily: Int?, starterPackUsed: Bool?) async throws -> MeResponse
    func devSetTier(_ tier: String, days: Int) async throws -> MeResponse

    // Sign in with Apple + cloud history (signed-in users).
    /// `POST /v1/account/apple`: Apple's one-time authorization code; the server keeps the refresh token so it can
    /// revoke it when the account is deleted.
    func sendAppleCode(_ authorizationCode: String) async throws
    /// `POST /v1/account/linked`: recent results of this (just linked) account become cloud creations.
    func accountLinked() async throws
    /// `POST /v1/account/merge`: moves a guest's credits and jobs into the signed-in account.
    func mergeGuest(token: String) async throws
    func listCreations(cursor: String?, limit: Int) async throws -> CloudCreationsPage
    func deleteCreation(_ id: String) async throws
    /// `POST /v1/creations/import` (idempotent by `clientId` = the local Creation id).
    func importCreation(uploadKey: String, lookId: String, createdAt: Date, clientId: String) async throws -> CloudCreation
}

/// One cloud creation (`GET /v1/creations`). `url` is presigned for an hour: use it right away, never store it.
struct CloudCreation: Codable, Equatable, Sendable {
    var id: String
    var lookId: String
    var jobId: String?
    var clientId: String?
    var width: Int?
    var height: Int?
    var createdAt: String
    var url: String

    var created: Date? { MeResponse.parseDate(createdAt) }
}

struct CloudCreationsPage: Codable, Equatable, Sendable {
    var creations: [CloudCreation]
    var nextCursor: String?
}

/// One look in `GET /v1/looks`.
struct CatalogLookInfo: Codable, Equatable, Sendable {
    var id: String
    var kind: String
    var genders: [String]
    var cost: Int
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
    /// The AI consent text version the profile agreed to (nil = none).
    var aiConsentVersion: Int? = nil
    var aiConsentAt: String? = nil
    /// Payments fields (backend 2026-12-19). Optional so older servers still decode.
    var planName: String? = nil   // "plan" (same value as `tier`)
    var expiresAt: String? = nil
    var willRenew: Bool? = nil
    var total: Int? = nil
    var starterAvailable: Bool? = nil

    enum CodingKeys: String, CodingKey {
        case userId, isGuest, tier, tierExpiresAt, dailyCredits, purchasedCredits, totalCredits, starterPackEligible
        case aiConsentVersion, aiConsentAt, expiresAt, willRenew, total, starterAvailable
        case planName = "plan"
    }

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
    var lookId: String? = nil
    var finishedAt: String? = nil

    var finished: Date? { finishedAt.flatMap(MeResponse.parseDate) }
}

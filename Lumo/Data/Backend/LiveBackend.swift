import Foundation

/// `BackendService` over HTTPS (`APIClient`).
struct LiveBackend: BackendService {
    let client: APIClient

    func me() async throws -> MeResponse {
        try await client.get("v1/me")
    }

    func looks() async throws -> [CatalogLookInfo] {
        struct List: Decodable { let looks: [CatalogLookInfo] }
        return try await client.get("v1/looks", as: List.self).looks
    }

    func createUpload(contentLength: Int?) async throws -> UploadTicket {
        struct Body: Encodable { let contentLength: Int? }
        return try await client.post("v1/uploads", Body(contentLength: contentLength))
    }

    func upload(_ data: Data, to ticket: UploadTicket) async throws {
        guard let url = URL(string: ticket.uploadUrl) else { throw BackendError.server(status: 0, code: "bad_upload_url") }
        var request = URLRequest(url: url)
        request.httpMethod = ticket.method
        request.timeoutInterval = 60
        for (name, value) in ticket.headers { request.setValue(value, forHTTPHeaderField: name) }
        let (_, response) = try await APIClient.perform(client.session, { var r = request; r.httpBody = data; return r }())
        guard (200..<300).contains(response.statusCode) else {
            throw BackendError.server(status: response.statusCode, code: "upload_failed")
        }
    }

    func createJob(lookId: String, gender: LookGender, inputKey: String, idempotencyKey: String) async throws -> JobCreated {
        struct Body: Encodable { let lookId, inputKey, idempotencyKey, gender: String }
        return try await client.post("v1/jobs", Body(lookId: lookId, inputKey: inputKey, idempotencyKey: idempotencyKey,
                                                     gender: gender.rawValue))
    }

    func job(_ id: String) async throws -> JobState {
        try await client.get("v1/jobs/\(id)")
    }

    func undeliveredJobs() async throws -> [JobState] {
        struct List: Decodable { let jobs: [JobState] }
        return try await client.get("v1/jobs/undelivered", as: List.self).jobs
    }

    func deleteResults(includeActive: Bool) async throws {
        struct Deleted: Decodable { let deleted: Bool }
        _ = try await client.delete("v1/results?include_active=\(includeActive)", as: Deleted.self)
    }

    func deleteJobResult(_ jobId: String) async throws {
        struct Deleted: Decodable { let deleted: Bool }
        _ = try await client.delete("v1/jobs/\(jobId)/result", as: Deleted.self)
    }

    func setConsent(version: Int) async throws -> MeResponse {
        struct Body: Encodable { let version: Int }
        return try await client.put("v1/me/consent", Body(version: version))
    }

    func withdrawConsent() async throws -> MeResponse {
        try await client.delete("v1/me/consent")
    }

    func reportDownloadFailed(status: Int?, error: String) async throws {
        struct Body: Encodable { let status: Int?, error: String }
        struct Logged: Decodable { let ok: Bool }
        _ = try await client.post("v1/events/download-failed", Body(status: status, error: error), as: Logged.self)
    }

    func reportSessionReplaced(reason: String) async throws {
        struct Body: Encodable { let reason: String }
        struct Logged: Decodable { let ok: Bool }
        _ = try await client.post("v1/events/session-replaced", Body(reason: reason), as: Logged.self)
    }

    func deleteAccount() async throws {
        struct Deleted: Decodable { let deleted: Bool }
        _ = try await client.delete("v1/account", as: Deleted.self)
    }

    func devSetCredits(purchased: Int?, daily: Int?, starterPackUsed: Bool?) async throws -> MeResponse {
        struct Body: Encodable { let purchased: Int?, daily: Int?, starterPackUsed: Bool? }
        return try await client.post("v1/dev/credits", Body(purchased: purchased, daily: daily, starterPackUsed: starterPackUsed))
    }

    func devSetTier(_ tier: String, days: Int) async throws -> MeResponse {
        struct Body: Encodable { let tier: String, days: Int }
        return try await client.post("v1/dev/tier", Body(tier: tier, days: days))
    }

    // MARK: Account + cloud history

    func sendAppleCode(_ authorizationCode: String) async throws {
        struct Body: Encodable { let authorizationCode: String }
        struct Stored: Decodable { let stored: Bool }
        _ = try await client.post("v1/account/apple", Body(authorizationCode: authorizationCode), as: Stored.self)
    }

    func accountLinked() async throws {
        struct Promoted: Decodable { let promoted: Int }
        _ = try await client.post("v1/account/linked", APIClient.Empty(), as: Promoted.self)
    }

    func mergeGuest(token: String) async throws {
        struct Body: Encodable { let guestToken: String }
        struct Merged: Decodable { let merged: Bool }
        _ = try await client.post("v1/account/merge", Body(guestToken: token), as: Merged.self)
    }

    func listCreations(cursor: String?, limit: Int) async throws -> CloudCreationsPage {
        var path = "v1/creations?limit=\(limit)"
        if let cursor, let escaped = cursor.addingPercentEncoding(withAllowedCharacters: .alphanumerics) {
            path += "&cursor=\(escaped)"
        }
        return try await client.get(path)
    }

    func deleteCreation(_ id: String) async throws {
        struct Deleted: Decodable { let deleted: Bool }
        _ = try await client.delete("v1/creations/\(id)", as: Deleted.self)
    }

    func importCreation(uploadKey: String, lookId: String, createdAt: Date, clientId: String) async throws -> CloudCreation {
        struct Body: Encodable { let uploadKey, lookId, createdAt, clientId: String }
        struct Imported: Decodable { let creation: CloudCreation }
        let when = ISO8601DateFormatter().string(from: createdAt)
        let body = Body(uploadKey: uploadKey, lookId: lookId, createdAt: when, clientId: clientId)
        return try await client.post("v1/creations/import", body, as: Imported.self).creation
    }
}

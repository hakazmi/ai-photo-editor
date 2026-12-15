import Foundation

/// `BackendService` over HTTPS (`APIClient`).
struct LiveBackend: BackendService {
    let client: APIClient

    func me() async throws -> MeResponse {
        try await client.get("v1/me")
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
}

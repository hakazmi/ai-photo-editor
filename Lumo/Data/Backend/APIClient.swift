import Foundation

/// Typed errors for the Lumo backend (`{ "error": { "code", "message" } }`) and the network.
enum BackendError: Error, Equatable, Sendable {
    case insufficientCredits
    case blocked
    case guestNoCloud
    case notFound
    /// No connection / timeout / no session yet: keep pending work and retry.
    case network
    case server(status: Int, code: String)

    /// Worth retrying later with the same request (pending jobs stay pending).
    var isTransient: Bool {
        switch self {
        case .network: true
        case .server(let status, _): status >= 500 || status == 429 || status == 401
        default: false
        }
    }

    /// Maps an HTTP status + the backend's error code.
    static func from(status: Int, code: String?) -> BackendError {
        switch (status, code) {
        case (402, _), (_, "insufficient_credits"): .insufficientCredits
        case (_, "blocked"): .blocked
        case (403, "guest_no_cloud"), (_, "guest_no_cloud"): .guestNoCloud
        case (404, _): .notFound
        default: .server(status: status, code: code ?? "http_\(status)")
        }
    }
}

/// The backend's JSON client (async/await): base URL from `AppConfig.apiBaseURL`, a bearer token from the current
/// Supabase session, snake_case JSON, errors decoded into `BackendError`. Never logs tokens or bodies.
struct APIClient: Sendable {
    typealias TokenProvider = @Sendable () async throws -> String

    let baseURL: URL
    let token: TokenProvider
    let session: URLSession

    init(baseURL: URL, session: URLSession = .shared, token: @escaping TokenProvider) {
        self.baseURL = baseURL
        self.session = session
        self.token = token
    }

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }()

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        return encoder
    }()

    func get<T: Decodable>(_ path: String, as type: T.Type = T.self) async throws -> T {
        try await send("GET", path, body: Optional<Empty>.none)
    }

    func post<T: Decodable, B: Encodable>(_ path: String, _ body: B, as type: T.Type = T.self) async throws -> T {
        try await send("POST", path, body: body)
    }

    func delete<T: Decodable>(_ path: String, as type: T.Type = T.self) async throws -> T {
        try await send("DELETE", path, body: Optional<Empty>.none)
    }

    private func send<T: Decodable, B: Encodable>(_ method: String, _ path: String, body: B?) async throws -> T {
        var request = URLRequest(url: Self.url(baseURL, path))
        request.httpMethod = method
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            request.setValue("Bearer \(try await token())", forHTTPHeaderField: "Authorization")
        } catch {
            throw BackendError.network   // no session yet (offline sign-in): treat like no connection
        }
        if let body {
            request.httpBody = try Self.encoder.encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await Self.perform(session, request)
        guard (200..<300).contains(response.statusCode) else {
            throw BackendError.from(status: response.statusCode, code: Self.errorCode(data))
        }
        do {
            return try Self.decoder.decode(T.self, from: data)
        } catch {
            throw BackendError.server(status: response.statusCode, code: "bad_response")
        }
    }

    /// Runs a request; URL errors (offline, timeout, DNS) become `.network`.
    static func perform(_ session: URLSession, _ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw BackendError.network }
            return (data, http)
        } catch let error as BackendError {
            throw error
        } catch {
            throw BackendError.network
        }
    }

    /// `path` may carry a query (`v1/creations?limit=20`); appendingPathComponent would escape the "?".
    static func url(_ base: URL, _ path: String) -> URL {
        guard path.contains("?") else { return base.appendingPathComponent(path) }
        var root = base.absoluteString
        if !root.hasSuffix("/") { root += "/" }
        return URL(string: root + path) ?? base.appendingPathComponent(path)
    }

    static func errorCode(_ data: Data) -> String? {
        struct Envelope: Decodable { struct Inner: Decodable { let code: String }; let error: Inner }
        return (try? decoder.decode(Envelope.self, from: data))?.error.code
    }

    struct Empty: Codable, Sendable {}
}

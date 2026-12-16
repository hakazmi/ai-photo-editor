import Foundation

/// Typed errors for the Lumo backend (`{ "error": { "code", "message" } }`) and the network.
enum BackendError: Error, Equatable, Sendable {
    case insufficientCredits
    case blocked
    case guestNoCloud
    case notFound
    /// 403 `consent_required`: the profile has no AI consent (the app asks before sending a photo).
    case consentRequired
    /// 429 (e.g. `too_many_active_jobs`): tell the user right away, don't retry for long.
    case rateLimited(code: String)
    /// 401 from OUR API even after refreshing the session once. The session is kept ("Can't verify your account").
    case unauthorized
    /// Supabase reported the session permanently invalid (refresh token gone). See `BackendSession.handleSessionInvalid`.
    case sessionInvalid
    /// No connection / timeout / no session yet: keep pending work and retry.
    case network
    case server(status: Int, code: String)

    /// Worth retrying (with backoff, for a short while) with the same request; pending jobs stay pending.
    var isTransient: Bool {
        switch self {
        case .network, .unauthorized, .sessionInvalid: true
        case .server(let status, _): status >= 500
        default: false
        }
    }

    /// Maps an HTTP status + the backend's error code.
    static func from(status: Int, code: String?) -> BackendError {
        switch (status, code) {
        case (402, _), (_, "insufficient_credits"): .insufficientCredits
        case (_, "blocked"): .blocked
        case (403, "guest_no_cloud"), (_, "guest_no_cloud"): .guestNoCloud
        case (_, "consent_required"): .consentRequired
        case (401, _): .unauthorized
        case (429, _): .rateLimited(code: code ?? "rate_limited")
        case (404, _): .notFound
        default: .server(status: status, code: code ?? "http_\(status)")
        }
    }
}

/// The backend's JSON client (async/await): base URL from `AppConfig.apiBaseURL`, a bearer token from the current
/// Supabase session, snake_case JSON, errors decoded into `BackendError`. Never logs tokens or bodies.
/// A 401 refreshes the Supabase session once and retries. A second 401 calls `onUnauthorized` (the app shows "Can't
/// verify your account. Try again." and KEEPS the session) and throws `.unauthorized`. Only when Supabase itself says
/// the refresh token is permanently invalid (`IdentityError.sessionInvalid`) does it call `onSessionInvalid`.
/// Network errors, timeouts and 5xx while refreshing are `.network`. It never loops and never replaces a session.
struct APIClient: Sendable {
    /// `forceRefresh`: refresh the session first (after a 401).
    typealias TokenProvider = @Sendable (_ forceRefresh: Bool) async throws -> String

    let baseURL: URL
    let token: TokenProvider
    let session: URLSession
    let onUnauthorized: (@Sendable () async -> Void)?
    let onSessionInvalid: (@Sendable () async -> Void)?

    init(baseURL: URL, session: URLSession = .shared, onUnauthorized: (@Sendable () async -> Void)? = nil,
         onSessionInvalid: (@Sendable () async -> Void)? = nil, token: @escaping TokenProvider) {
        self.baseURL = baseURL
        self.session = session
        self.onUnauthorized = onUnauthorized
        self.onSessionInvalid = onSessionInvalid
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

    func put<T: Decodable, B: Encodable>(_ path: String, _ body: B, as type: T.Type = T.self) async throws -> T {
        try await send("PUT", path, body: body)
    }

    func delete<T: Decodable>(_ path: String, as type: T.Type = T.self) async throws -> T {
        try await send("DELETE", path, body: Optional<Empty>.none)
    }

    private func send<T: Decodable, B: Encodable>(_ method: String, _ path: String, body: B?) async throws -> T {
        var request = URLRequest(url: Self.url(baseURL, path))
        request.httpMethod = method
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = try Self.encoder.encode(body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        var (data, response) = try await authorized(request, forceRefresh: false)
        if response.statusCode == 401 {
            // Expired or revoked access token: refresh the session once and retry.
            (data, response) = try await authorized(request, forceRefresh: true)
            if response.statusCode == 401 {
                await onUnauthorized?()
                throw BackendError.unauthorized
            }
        }
        guard (200..<300).contains(response.statusCode) else {
            throw BackendError.from(status: response.statusCode, code: Self.errorCode(data))
        }
        do {
            return try Self.decoder.decode(T.self, from: data)
        } catch {
            throw BackendError.server(status: response.statusCode, code: "bad_response")
        }
    }

    private func authorized(_ request: URLRequest, forceRefresh: Bool) async throws -> (Data, HTTPURLResponse) {
        var request = request
        do {
            request.setValue("Bearer \(try await token(forceRefresh))", forHTTPHeaderField: "Authorization")
        } catch IdentityError.sessionInvalid {
            await onSessionInvalid?()   // Supabase: the refresh token is gone for good
            throw BackendError.sessionInvalid
        } catch {
            throw BackendError.network   // offline, timeout, 5xx while refreshing, or no session yet
        }
        return try await Self.perform(session, request)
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

import Auth
import Foundation
import Observation

/// The connection to the Lumo backend, in the environment of every screen.
/// - Live: a Supabase anonymous guest (session in the Keychain, tokens refreshed by the SDK; no login screen),
///   `GET /v1/me` into the `CreditStore`, Delete account. Signing in can fail (offline): the app still opens, AI
///   actions show "Can't connect" with Try again, the Filters / Adjust editor works as before.
/// - Mock (UI tests, previews, `-useMockBackend`, no backend config): always connected, nothing leaves the phone.
@MainActor
@Observable
final class BackendSession {
    enum State: Equatable { case connecting, connected, offline }

    private(set) var state: State
    let isLive: Bool

    @ObservationIgnored let backend: BackendService?
    @ObservationIgnored private let auth: AuthClient?
    @ObservationIgnored private let credits: CreditStore
    /// The credit store this session reconciles.
    var creditStore: CreditStore { credits }
    @ObservationIgnored private var connectTask: Task<Void, Never>?

    /// Mock world.
    init(mockWith credits: CreditStore) {
        self.credits = credits
        backend = nil
        auth = nil
        isLive = false
        state = .connected
    }

    /// Live world: `auth` signs in, `backend` calls the API with its tokens.
    init(auth: AuthClient, backend: BackendService, credits: CreditStore) {
        self.auth = auth
        self.backend = backend
        self.credits = credits
        isLive = true
        state = .connecting
    }

    /// The live session from `AppConfig` (nil when the build has no backend config). `ephemeral` keeps the guest
    /// session in memory instead of the Keychain (the live end-to-end test).
    static func live(credits: CreditStore, ephemeral: Bool = false) -> BackendSession? {
        guard AppConfig.hasBackendConfig, let supabase = URL(string: AppConfig.supabaseURL),
              let api = URL(string: AppConfig.apiBaseURL) else { return nil }
        let auth = AuthClient(url: supabase.appendingPathComponent("auth/v1"),
                              headers: ["apikey": AppConfig.supabaseAnonKey],
                              localStorage: ephemeral ? MemoryAuthStorage() : KeychainLocalStorage() as any AuthLocalStorage,
                              emitLocalSessionAsInitialSession: true)
        let client = APIClient(baseURL: api) { try await auth.session.accessToken }
        return BackendSession(auth: auth, backend: LiveBackend(client: client), credits: credits)
    }

    /// AI actions are possible (signed in and the server answered recently).
    var canUseAI: Bool { state == .connected }

    // MARK: Connecting

    /// Launch, foreground, Try again: signs in (anonymously, first launch only) and reloads the balance.
    func connect() async {
        guard isLive else { return }
        if let connectTask { return await connectTask.value }
        let task = Task { await self.performConnect() }
        connectTask = task
        await task.value
        connectTask = nil
    }

    private func performConnect() async {
        guard let auth else { return }
        if state != .connected { state = .connecting }
        do {
            if auth.currentSession == nil { _ = try await auth.signInAnonymously() }
            _ = try await auth.session   // refreshes an expired token
        } catch {
            state = .offline
            return
        }
        await refreshCredits()
    }

    /// `GET /v1/me` → the credit store. A failure marks the app offline (pending jobs keep retrying).
    func refreshCredits() async {
        guard let backend else { return }
        do {
            credits.apply(try await backend.me())
            state = .connected
        } catch BackendError.network {
            state = .offline
        } catch {
            // Server error: keep the last balance; AI actions stay available (the job call reports the problem).
            if state == .connecting { state = .offline }
        }
    }

    // MARK: Account

    /// Delete account: the server deletes the user and their stored files; this phone drops every creation and
    /// pending job, signs out and starts a new guest. Throws when the server couldn't delete (nothing local changes).
    func deleteAccount(jobs: JobStore) async throws {
        if let backend {
            try await backend.deleteAccount()
        }
        jobs.removeEverything(remote: false)
        guard let auth else { return }
        try? await auth.signOut(scope: .local)
        state = .connecting
        await performConnect()
    }
}

/// Session storage that forgets everything when the process ends (tests).
final class MemoryAuthStorage: AuthLocalStorage, @unchecked Sendable {
    private var values: [String: Data] = [:]
    private let lock = NSLock()

    func store(key: String, value: Data) throws { lock.withLock { values[key] = value } }
    func retrieve(key: String) throws -> Data? { lock.withLock { values[key] } }
    func remove(key: String) throws { _ = lock.withLock { values.removeValue(forKey: key) } }
}

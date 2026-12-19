import Auth
import Foundation
import Observation

/// The connection to the Lumo backend and the account, in the environment of every screen.
/// - Live: a Supabase anonymous guest (session in the Keychain, tokens refreshed by the SDK; no login screen), who
///   can link Sign in with Apple (`BackendSession+Account.swift`); `GET /v1/me` into the `CreditStore`; cloud
///   history for signed-in users. Signing in can fail (offline): the app still opens, AI actions show "Can't
///   connect" with Try again, the Filters / Adjust editor works as before.
/// - Mock (UI tests, previews, `-useMockBackend`, no backend config): always connected, a `MockIdentity`, nothing
///   leaves the phone.
@MainActor
@Observable
final class BackendSession {
    enum State: Equatable { case connecting, connected, offline }

    /// Who is using the app.
    enum Account: Equatable {
        case guest
        case apple(name: String?, email: String?)

        var isSignedIn: Bool { self != .guest }
    }

    internal(set) var state: State
    var account: Account = .guest
    /// A sign-in is running (buttons show progress).
    var isSigningIn = false
    let isLive: Bool

    @ObservationIgnored let backend: BackendService?
    @ObservationIgnored let identity: IdentityProvider
    @ObservationIgnored let appleChecker: AppleCredentialChecker
    @ObservationIgnored let defaults: UserDefaults?
    @ObservationIgnored let credits: CreditStore
    /// Creations (pending jobs, delete account; the cloud cache when the library is on). Set by the app shell.
    @ObservationIgnored weak var jobs: JobStore?
    /// The AI consent; re-sent after `/v1/me` when the server lacks it. Set by the app shell.
    @ObservationIgnored weak var consent: AIConsent?
    /// The cloud library (`AppConfig.cloudLibraryEnabled`, off): no cloud fetch, no import after sign-in.
    @ObservationIgnored var cloudLibraryEnabled = AppConfig.cloudLibraryEnabled
    /// "Can't verify your account" (toast) or "Your session expired" (sheet); see `BackendSession+Auth.swift`.
    var authNotice: AuthNotice?
    @ObservationIgnored var isReplacingSession = false
    /// The Supabase user id after every account update (launch, sign-in / merge, new guest). Live only.
    @ObservationIgnored var onUserId: (@MainActor (String) async -> Void)?
    /// The credit store this session reconciles.
    var creditStore: CreditStore { credits }
    @ObservationIgnored private var connectTask: Task<Void, Never>?

    static let appleUserKey = "account.appleUserId"

    /// Mock world (`-signedIn` starts signed in with a sample Apple account).
    convenience init(mockWith credits: CreditStore, signedIn: Bool = false) {
        let user = signedIn ? MockIdentity.sampleAppleUser : IdentityUser(id: "mock-guest", isAnonymous: true)
        self.init(identity: MockIdentity(user: user), backend: nil, credits: credits, defaults: nil,
                  appleChecker: MockAppleChecker())
        account = Self.account(for: user)
    }

    /// `backend` nil = the mock world (always connected).
    init(identity: IdentityProvider, backend: BackendService?, credits: CreditStore, defaults: UserDefaults? = .standard,
         appleChecker: AppleCredentialChecker = LiveAppleCredentialChecker()) {
        self.identity = identity
        self.backend = backend
        self.credits = credits
        self.defaults = defaults
        self.appleChecker = appleChecker
        isLive = backend != nil
        state = backend == nil ? .connected : .connecting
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
        let identity = SupabaseIdentity(auth: auth)
        let hook = AuthRecoveryHook()
        let client = APIClient(baseURL: api, onUnauthorized: { await hook.unauthorized() },
                               onSessionInvalid: { await hook.sessionInvalid() }) { refresh in
            refresh ? try await identity.refreshedAccessToken() : try await identity.accessToken()
        }
        let session = BackendSession(identity: identity, backend: LiveBackend(client: client), credits: credits,
                                     defaults: ephemeral ? nil : .standard)
        hook.session = session
        return session
    }

    /// AI actions are possible (signed in and the server answered recently).
    var canUseAI: Bool { state == .connected }

    // MARK: Connecting

    /// Launch, foreground, Try again: signs in (anonymously, first launch only), checks the Apple credential,
    /// reloads the balance and (signed in) the cloud history.
    func connect() async {
        if let connectTask { return await connectTask.value }
        let task = Task { await self.performConnect() }
        connectTask = task
        await task.value
        connectTask = nil
    }

    func performConnect() async {
        if isLive, state != .connected { state = .connecting }
        do {
            if await identity.currentUser() == nil { try await identity.signInAnonymously() }
            if isLive { _ = try await identity.accessToken() }   // refreshes an expired token
        } catch IdentityError.sessionInvalid {
            await updateAccount()
            await handleSessionInvalid()   // Supabase: gone for good (never for offline / 5xx)
            return
        } catch {
            state = .offline   // offline, timeout, 5xx: keep the session, try again later
            return
        }
        await updateAccount()
        if await signOutIfAppleRevoked() { return }
        await refreshCredits()
        await syncCloud()
    }

    func updateAccount() async {
        let user = await identity.currentUser()
        account = Self.account(for: user)
        if isLive, let id = user?.id { await onUserId?(id) }   // RevenueCat follows the Supabase user id
        jobs?.cloud = account.isSignedIn && cloudLibraryEnabled ? backend : nil
    }

    static func account(for user: IdentityUser?) -> Account {
        guard let user, !user.isAnonymous else { return .guest }
        return .apple(name: user.fullName, email: user.email)
    }

    /// `GET /v1/me` → the credit store. A failure marks the app offline (pending jobs keep retrying).
    func refreshCredits() async {
        guard let backend else { return }
        do {
            let me = try await backend.me()
            credits.apply(me)
            state = .connected
            await consent?.sync(with: me)
        } catch BackendError.network {
            state = .offline
        } catch {
            // Server error: keep the last balance; AI actions stay available (the job call reports the problem).
            if state == .connecting { state = .offline }
        }
    }

    /// Signed in with the cloud library on: the cloud history into the local cache (best effort).
    func syncCloud() async {
        guard cloudLibraryEnabled, account.isSignedIn, let backend, let jobs else { return }
        try? await jobs.syncCloud(backend)
    }

    // MARK: Delete account

    /// Delete account: the server revokes Apple, deletes the user and their stored files; this phone drops every
    /// creation and pending job, signs out and starts a new guest. Throws when the server couldn't delete (nothing
    /// local changes).
    func deleteAccount(jobs: JobStore) async throws {
        if let backend {
            try await backend.deleteAccount()
        }
        jobs.removeEverything(remote: false)
        await resetToGuest()
    }

    /// Signs out locally and starts a new anonymous guest.
    func resetToGuest() async {
        await identity.signOut()
        defaults?.removeObject(forKey: Self.appleUserKey)
        jobs?.cloud = nil
        account = .guest
        if isLive { state = .connecting }
        await performConnect()
    }
}

/// Lets the API client reach the session after it's made (the client is built first).
final class AuthRecoveryHook: @unchecked Sendable {
    weak var session: BackendSession?

    func unauthorized() async {
        await session?.handleUnauthorizedResponse()
    }

    func sessionInvalid() async {
        await session?.handleSessionInvalid()
    }
}

/// Mock world: Apple never revokes.
struct MockAppleChecker: AppleCredentialChecker {
    var revoked = false
    func isRevoked(userId: String) async -> Bool { revoked }
}

/// Session storage that forgets everything when the process ends (tests).
final class MemoryAuthStorage: AuthLocalStorage, @unchecked Sendable {
    private var values: [String: Data] = [:]
    private let lock = NSLock()

    func store(key: String, value: Data) throws { lock.withLock { values[key] = value } }
    func retrieve(key: String) throws -> Data? { lock.withLock { values[key] } }
    func remove(key: String) throws { _ = lock.withLock { values.removeValue(forKey: key) } }
}

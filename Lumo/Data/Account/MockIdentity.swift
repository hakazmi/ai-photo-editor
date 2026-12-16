import Foundation

/// In-memory identity for the mock world (UI tests, previews) and unit tests: a guest until `linkApple`.
/// `appleOwners` lists Apple user ids that already have an account (the "new phone" merge path).
actor MockIdentity: IdentityProvider {
    private(set) var user: IdentityUser?
    private var appleOwners: [String: IdentityUser]
    /// Every call, in order (tests).
    private(set) var calls: [String] = []
    /// `signInApple` refuses a reused token once (tests the "ask Apple again" path).
    private var refusesReusedToken: Bool

    init(user: IdentityUser? = nil, appleOwners: [String: IdentityUser] = [:], refusesReusedToken: Bool = false) {
        self.user = user
        self.appleOwners = appleOwners
        self.refusesReusedToken = refusesReusedToken
    }

    /// A signed-in mock person (DEBUG `-signedIn`, screenshots).
    static let sampleAppleUser = IdentityUser(id: "mock-apple-user", isAnonymous: false,
                                              email: "alex.morgan@privaterelay.appleid.com", fullName: "Alex Morgan")

    func currentUser() async -> IdentityUser? { user }

    func accessToken() async throws -> String {
        if let tokenError { throw tokenError }
        guard let user else { throw IdentityError.failed }
        return "token-\(user.id)"
    }

    /// Tests: how many refreshes were asked for, and what they (or plain token reads) throw:
    /// `IdentityError.sessionInvalid` (Supabase: gone for good) or any other error (offline, 5xx).
    private(set) var refreshes = 0
    private var refreshError: Error?
    private var tokenError: Error?
    func setRefreshError(_ error: Error?) { refreshError = error }
    func setTokenError(_ error: Error?) { tokenError = error }

    func refreshedAccessToken() async throws -> String {
        refreshes += 1
        if let refreshError { throw refreshError }
        return try await accessToken()
    }

    func signInAnonymously() async throws {
        calls.append("anonymous")
        tokenError = nil
        refreshError = nil
        user = IdentityUser(id: "guest-\(UUID().uuidString.prefix(8))", isAnonymous: true)
    }

    func linkApple(_ credential: AppleCredential) async throws {
        calls.append("link")
        guard let current = user, current.isAnonymous else { throw IdentityError.failed }
        if appleOwners[credential.userId] != nil { throw IdentityError.alreadyLinked }
        let linked = IdentityUser(id: current.id, isAnonymous: false, email: credential.email, fullName: current.fullName)
        appleOwners[credential.userId] = linked
        user = linked
    }

    func signInApple(_ credential: AppleCredential) async throws {
        calls.append("signIn")
        tokenError = nil
        refreshError = nil
        if refusesReusedToken {
            refusesReusedToken = false
            throw IdentityError.needsFreshAppleToken
        }
        // Like Supabase: an Apple ID with no account yet gets a new (signed-in) user.
        let owner = appleOwners[credential.userId]
            ?? IdentityUser(id: "apple-\(credential.userId)", isAnonymous: false, email: credential.email,
                            fullName: credential.fullName)
        appleOwners[credential.userId] = owner
        user = owner
    }

    func setFullName(_ name: String) async throws {
        calls.append("name")
        user?.fullName = name
    }

    func signOut() async {
        calls.append("signOut")
        user = nil
    }
}

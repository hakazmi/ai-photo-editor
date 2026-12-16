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
        guard let user else { throw IdentityError.failed }
        return "token-\(user.id)"
    }

    func signInAnonymously() async throws {
        calls.append("anonymous")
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
        if refusesReusedToken {
            refusesReusedToken = false
            throw IdentityError.needsFreshAppleToken
        }
        guard let owner = appleOwners[credential.userId] else { throw IdentityError.failed }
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

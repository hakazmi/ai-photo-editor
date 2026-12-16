import Auth
import Foundation

/// `IdentityProvider` over supabase-swift. Apple goes in as an ID token with the raw nonce:
/// `linkIdentityWithIdToken` (guest → Apple, same user id) and `signInWithIdToken` (an Apple ID that already has an
/// account). The session lives in the Keychain (or memory for tests) and the SDK refreshes it.
struct SupabaseIdentity: IdentityProvider {
    let auth: AuthClient

    func currentUser() async -> IdentityUser? {
        guard let user = auth.currentSession?.user else { return nil }
        var name: String?
        if case .string(let value)? = user.userMetadata["full_name"], !value.isEmpty { name = value }
        return IdentityUser(id: user.id.uuidString, isAnonymous: user.isAnonymous, email: user.email, fullName: name)
    }

    func accessToken() async throws -> String {
        try await auth.session.accessToken
    }

    func signInAnonymously() async throws {
        _ = try await auth.signInAnonymously()
    }

    func linkApple(_ credential: AppleCredential) async throws {
        do {
            _ = try await auth.linkIdentityWithIdToken(credentials: Self.openID(credential))
        } catch let error as AuthError where error.errorCode == .identityAlreadyExists {
            throw IdentityError.alreadyLinked
        }
    }

    func signInApple(_ credential: AppleCredential) async throws {
        do {
            _ = try await auth.signInWithIdToken(credentials: Self.openID(credential))
        } catch let error as AuthError where Self.isStaleToken(error) {
            throw IdentityError.needsFreshAppleToken
        }
    }

    func setFullName(_ name: String) async throws {
        _ = try await auth.update(user: UserAttributes(data: ["full_name": .string(name)]))
    }

    func signOut() async {
        try? await auth.signOut(scope: .local)
    }

    private static func openID(_ credential: AppleCredential) -> OpenIDConnectCredentials {
        OpenIDConnectCredentials(provider: .apple, idToken: credential.idToken, nonce: credential.rawNonce)
    }

    /// The ID token was refused on reuse (expired, or the nonce was already used): Apple must be asked again.
    private static func isStaleToken(_ error: AuthError) -> Bool {
        switch error.errorCode {
        case .badJWT, .badOAuthCallback, .validationFailed: true
        default: error.message.localizedCaseInsensitiveContains("nonce") || error.message.localizedCaseInsensitiveContains("expired")
        }
    }
}

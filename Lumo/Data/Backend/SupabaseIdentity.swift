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
        let hadSession = auth.currentSession != nil
        do {
            return try await auth.session.accessToken
        } catch {
            throw Self.classify(error, hadSession: hadSession)
        }
    }

    func refreshedAccessToken() async throws -> String {
        let hadSession = auth.currentSession != nil
        do {
            return try await auth.refreshSession().accessToken
        } catch {
            throw Self.classify(error, hadSession: hadSession)
        }
    }

    /// `IdentityError.sessionInvalid` only when Supabase says the refresh token / session is gone for good. The SDK
    /// clears a session it was told is invalid and then reports `sessionMissing`; that counts only if there WAS a
    /// session (a first launch that never signed in isn't "invalid"). Network errors, timeouts and 5xx stay as they are.
    static func classify(_ error: Error, hadSession: Bool) -> Error {
        guard let auth = error as? AuthError else { return error }
        switch auth {
        case .sessionMissing:
            return hadSession ? IdentityError.sessionInvalid : error
        case .api(let message, let code, _, let response):
            if permanentCodes.contains(code) { return IdentityError.sessionInvalid }
            let lower = message.lowercased()
            let tokenRefused = lower.contains("invalid refresh token") || lower.contains("invalid_grant")
                || lower.contains("refresh token not found")
            if (400..<500).contains(response.statusCode), tokenRefused { return IdentityError.sessionInvalid }
            return error
        default:
            return error
        }
    }

    static let permanentCodes: Set<ErrorCode> = [
        .refreshTokenNotFound, .refreshTokenAlreadyUsed, .sessionNotFound, .sessionExpired, .userNotFound, .userBanned,
    ]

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

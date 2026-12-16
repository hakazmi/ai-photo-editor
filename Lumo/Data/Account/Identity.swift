import AuthenticationServices
import CryptoKit
import Foundation

/// What Sign in with Apple returned. `fullName` / `email` are only given on the first sign-in with this app.
struct AppleCredential: Equatable, Sendable {
    var userId: String
    var idToken: String
    /// The raw nonce; Apple got its SHA-256 (`AppleNonce.sha256`), Supabase gets this one.
    var rawNonce: String
    var authorizationCode: String?
    var fullName: String?
    var email: String?
}

/// Nonce for Sign in with Apple: a random string; the request carries its SHA-256 (hex), Supabase the raw value.
enum AppleNonce {
    private static let charset = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVXYZabcdefghijklmnopqrstuvwxyz-._")

    static func make(length: Int = 32) -> String {
        var bytes = [UInt8](repeating: 0, count: length)
        if SecRandomCopyBytes(kSecRandomDefault, length, &bytes) != errSecSuccess {
            var generator = SystemRandomNumberGenerator()
            bytes = bytes.map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        }
        return String(bytes.map { charset[Int($0) % charset.count] })
    }

    static func sha256(_ input: String) -> String {
        SHA256.hash(data: Data(input.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// The signed-in person as the auth provider knows them.
struct IdentityUser: Equatable, Sendable {
    var id: String
    var isAnonymous: Bool
    var email: String?
    var fullName: String?
}

enum IdentityError: Error, Equatable {
    /// This Apple ID already belongs to another account (e.g. a new phone): sign in to it and merge the guest.
    case alreadyLinked
    /// The Apple ID token can't be used again: ask Apple for a new one.
    case needsFreshAppleToken
    /// Supabase itself says the session is gone for good (refresh token not found / already used / invalid grant,
    /// session or user not found). The ONLY case in which the app may replace the session. Never thrown for network
    /// errors, timeouts or 5xx.
    case sessionInvalid
    case failed
}

/// The auth side (Supabase in the app, fakes in tests). Linking keeps the user id: a guest who signs in with Apple
/// keeps their credits and history.
protocol IdentityProvider: Sendable {
    func currentUser() async -> IdentityUser?
    /// A valid access token (refreshed when needed). Throws `IdentityError.sessionInvalid` only when Supabase reports
    /// the session permanently invalid; anything else (offline, 5xx) is a temporary error.
    func accessToken() async throws -> String
    /// Refreshes the session now and returns the new access token (after a 401). Same error rule as `accessToken`.
    func refreshedAccessToken() async throws -> String
    func signInAnonymously() async throws
    /// Links Apple to the current (anonymous) user. Throws `IdentityError.alreadyLinked` when the Apple ID is taken.
    func linkApple(_ credential: AppleCredential) async throws
    /// Signs in to the account that owns this Apple ID.
    func signInApple(_ credential: AppleCredential) async throws
    func setFullName(_ name: String) async throws
    func signOut() async
}

/// Whether the person stopped using Apple ID with this app (Settings → Apple ID → Sign in with Apple).
protocol AppleCredentialChecker: Sendable {
    func isRevoked(userId: String) async -> Bool
}

struct LiveAppleCredentialChecker: AppleCredentialChecker {
    func isRevoked(userId: String) async -> Bool {
        await withCheckedContinuation { continuation in
            ASAuthorizationAppleIDProvider().getCredentialState(forUserID: userId) { state, _ in
                continuation.resume(returning: state == .revoked || state == .notFound)
            }
        }
    }
}

extension ASAuthorizationAppleIDCredential {
    /// Our credential from Apple's, with the nonce that went into the request.
    func appleCredential(rawNonce: String) -> AppleCredential? {
        guard let token = identityToken.flatMap({ String(data: $0, encoding: .utf8) }) else { return nil }
        let name = fullName.map { PersonNameComponentsFormatter.localizedString(from: $0, style: .default) }
        return AppleCredential(userId: user, idToken: token, rawNonce: rawNonce,
                               authorizationCode: authorizationCode.flatMap { String(data: $0, encoding: .utf8) },
                               fullName: name?.isEmpty == false ? name : nil, email: email)
    }
}

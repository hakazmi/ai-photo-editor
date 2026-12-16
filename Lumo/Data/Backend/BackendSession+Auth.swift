import Foundation

/// What the app shows when the account can't be verified.
enum AuthNotice: Equatable {
    /// Our API refused the token even after one refresh: "Can't verify your account. Try again." The session stays.
    case cantVerify
    /// Supabase says the session is gone for good and the account has something to lose (purchased credits, an
    /// Apple account): "Your session expired. Sign in with Apple to keep your credits." A new guest starts only if
    /// the person dismisses it.
    case sessionExpired
}

/// Guest credit safety. The app NEVER makes a new anonymous guest because our API answered 401/403, or because of a
/// network error, timeout or 5xx. Only Supabase reporting the refresh token permanently invalid
/// (`IdentityError.sessionInvalid`) can replace the session, and then only silently for a guest with no purchased
/// credits (last known from `/v1/me`); otherwise the person is asked first. Every replacement is reported to the
/// backend (`POST /v1/events/session-replaced`, logged as a count only).
extension BackendSession {
    enum ReplacementReason: String {
        /// A guest with no purchased credits: replaced without asking.
        case invalidSession = "invalid_session"
        /// The person dismissed "Your session expired".
        case dismissedPrompt = "dismissed_prompt"
        /// The person signed in with Apple from "Your session expired".
        case appleAfterExpiry = "apple_after_expiry"
    }

    /// A 401 from our API after one refresh: tell the person, keep the session.
    func handleUnauthorizedResponse() {
        guard authNotice != .sessionExpired else { return }
        authNotice = .cantVerify
    }

    /// The person tapped Try again on "Can't verify your account".
    func retryAfterCantVerify() async {
        authNotice = nil
        await connect()
    }

    /// Supabase: the session can't be refreshed, ever. Ask first when there's something to lose.
    func handleSessionInvalid() async {
        guard !isReplacingSession, authNotice != .sessionExpired else { return }
        if account.isSignedIn || credits.purchased > 0 {
            authNotice = .sessionExpired
            if isLive { state = .offline }   // AI actions wait until this is settled
            return
        }
        await replaceSession(.invalidSession)
    }

    /// "Not now" (or the sheet swiped away) on "Your session expired": start a new guest.
    func dismissSessionExpired() async {
        guard authNotice == .sessionExpired else { return }
        authNotice = nil
        await replaceSession(.dismissedPrompt)
    }

    /// Sign in with Apple from "Your session expired": there's no valid session to link to, so this signs in to the
    /// account that owns the Apple ID (or Supabase creates one).
    func signInAfterExpiry(_ credential: AppleCredential) async throws {
        isSigningIn = true
        defer { isSigningIn = false }
        isReplacingSession = true
        defer { isReplacingSession = false }
        try await identity.signInApple(credential)
        if let name = credential.fullName { try? await identity.setFullName(name) }
        defaults?.set(credential.userId, forKey: Self.appleUserKey)
        authNotice = nil
        await updateAccount()
        if let backend, let code = credential.authorizationCode { try? await backend.sendAppleCode(code) }
        await refreshCredits()
        await reportReplacement(.appleAfterExpiry)
        if let jobs { await jobs.recoverUndelivered() }
    }

    private func replaceSession(_ reason: ReplacementReason) async {
        isReplacingSession = true
        defer { isReplacingSession = false }
        await resetToGuest()
        await reportReplacement(reason)
    }

    private func reportReplacement(_ reason: ReplacementReason) async {
        try? await backend?.reportSessionReplaced(reason: reason.rawValue)
    }
}

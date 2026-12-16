import Foundation

/// Sign in with Apple on top of the guest, sign out, and the revoked-credential check.
extension BackendSession {
    /// Guest → Apple.
    /// - Link: Apple joins the current anonymous user (same id: credits and history stay). Saves Apple's name.
    /// - Already linked (e.g. a new phone): keep the guest's token, sign in to the account that owns this Apple ID
    ///   (asking Apple again when the ID token can't be reused), then merge the guest into it.
    /// Then (live): Apple's code → server (token revocation), merge, `account/linked`, cloud history + import of this
    /// phone's creations, `/v1/me`. `askAppleAgain` shows the Apple sheet once more.
    func signInWithApple(_ credential: AppleCredential,
                         askAppleAgain: (() async throws -> AppleCredential)? = nil) async throws {
        if authNotice == .sessionExpired { return try await signInAfterExpiry(credential) }
        isSigningIn = true
        defer { isSigningIn = false }
        let guestToken = isLive ? try? await identity.accessToken() : nil
        var credential = credential
        var merged = false
        do {
            try await identity.linkApple(credential)
            if let name = credential.fullName { try? await identity.setFullName(name) }
        } catch IdentityError.alreadyLinked {
            do {
                try await identity.signInApple(credential)
            } catch IdentityError.needsFreshAppleToken {
                guard let askAppleAgain else { throw IdentityError.needsFreshAppleToken }
                credential = try await askAppleAgain()
                try await identity.signInApple(credential)
            }
            merged = true
        }
        defaults?.set(credential.userId, forKey: Self.appleUserKey)
        await updateAccount()
        guard let backend else { return }   // mock world: nothing leaves the phone
        if let code = credential.authorizationCode { try? await backend.sendAppleCode(code) }
        if merged, let guestToken { try? await backend.mergeGuest(token: guestToken) }
        try? await backend.accountLinked()   // with the library off the server promotes nothing
        if cloudLibraryEnabled, let jobs {
            try? await jobs.syncCloud(backend)   // maps results the server just promoted (by job id): no duplicates
            await jobs.importLocal(backend)       // the rest of this phone's creations (idempotent by local id)
        }
        await refreshCredits()   // also re-sends the AI consent if the (merged) account lacks it
        if let jobs { await jobs.recoverUndelivered() }   // results the account made on another phone (3 days)
    }

    /// Profile → Sign out: creations stay on this phone (they aren't in the cloud). Looks still being made belong to
    /// the account, so they're dropped here (signing in again recovers finished ones for 3 days). A new guest starts.
    func signOut() async {
        if cloudLibraryEnabled {
            jobs?.removeEverything(remote: false)   // the local copy of the cloud library
        } else {
            jobs?.dropInProgress()
        }
        await resetToGuest()
    }

    /// Launch / foreground: Apple says this Apple ID stopped using the app → signed out like Sign out (creations
    /// stay on this phone), new guest. Returns true when it signed out.
    func signOutIfAppleRevoked() async -> Bool {
        guard account.isSignedIn, let appleUser = defaults?.string(forKey: Self.appleUserKey),
              await appleChecker.isRevoked(userId: appleUser) else { return false }
        await signOut()
        return true
    }
}

import SwiftUI

/// "Protect your credits": once, after a guest's first successful purchase (`RevenueCatPurchases.signInPromptPending`).
/// Never blocks the purchase; dismissible.
struct KeepCreditsSheet: View {
    let onDone: (_ signedIn: Bool) -> Void

    @State private var failed = false

    var body: some View {
        VStack(spacing: 12) {
            SheetIcon(systemImage: "lock.shield")
                .padding(.bottom, 6)
            Text("Protect your credits")
                .lumoStyle(.title)
                .foregroundStyle(LumoColor.textPrimary)
                .accessibilityIdentifier("keepCredits.title")
            Text("Sign in with Apple so you don't lose them if you delete the app.")
                .lumoStyle(.body)
                .foregroundStyle(LumoColor.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 8)
            AppleSignInButton(identifier: "keepCredits.apple") { outcome in
                switch outcome {
                case .signedIn: onDone(true)
                case .failed: failed = true
                case .cancelled: break
                }
            }
            GlassButton(title: "Not now") { onDone(false) }
                .accessibilityIdentifier("keepCredits.notNow")
            if failed {
                Text("Couldn't sign in. Try again.")
                    .lumoStyle(.subhead)
                    .foregroundStyle(LumoColor.destructiveText)
            }
        }
        .padding(.horizontal, LumoSpacing.textMargin)
        .padding(.top, 34)
        .frame(maxHeight: .infinity, alignment: .top)
        .lumoSheet(height: failed ? 420 : 396)
    }
}

/// Supabase says the session is gone for good and the account has purchased credits (or is an Apple account):
/// sign in with Apple, or dismiss (only then a new guest starts).
struct SessionExpiredSheet: View {
    let onNotNow: () -> Void

    @State private var failed = false

    var body: some View {
        VStack(spacing: 12) {
            SheetIcon(systemImage: "person.crop.circle.badge.clock")
                .padding(.bottom, 6)
            Text("Your session expired")
                .lumoStyle(.title)
                .foregroundStyle(LumoColor.textPrimary)
                .accessibilityIdentifier("sessionExpired.title")
            Text("Sign in with Apple to keep your credits.")
                .lumoStyle(.body)
                .foregroundStyle(LumoColor.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 8)
            AppleSignInButton(identifier: "sessionExpired.apple") { outcome in
                if outcome == .failed { failed = true }
            }
            GlassButton(title: "Not now", action: onNotNow)
                .accessibilityIdentifier("sessionExpired.notNow")
            if failed {
                Text("Couldn't sign in. Try again.")
                    .lumoStyle(.subhead)
                    .foregroundStyle(LumoColor.destructiveText)
            }
        }
        .padding(.horizontal, LumoSpacing.textMargin)
        .padding(.top, 34)
        .frame(maxHeight: .infinity, alignment: .top)
        .lumoSheet(height: failed ? 400 : 376)
    }
}

extension View {
    /// Presents "Your session expired" while `BackendSession.authNotice == .sessionExpired`. Applied on the root and on
    /// screens that are themselves sheets (Profile): SwiftUI presents only from the top-most one. Swiping it away
    /// counts as dismissing (then a new guest starts); signing in clears the notice first.
    func sessionExpiredPrompt() -> some View {
        modifier(SessionExpiredPrompt())
    }
}

private struct SessionExpiredPrompt: ViewModifier {
    @Environment(BackendSession.self) private var backend

    func body(content: Content) -> some View {
        content.sheet(isPresented: Binding(get: { backend.authNotice == .sessionExpired }, set: { _ in }),
                      onDismiss: { Task { await backend.dismissSessionExpired() } }) {
            SessionExpiredSheet(onNotNow: { Task { await backend.dismissSessionExpired() } })
        }
    }
}

/// "Sign out?" confirmation from Profile.
struct SignOutSheet: View {
    let onSignOut: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            SheetIcon(systemImage: "rectangle.portrait.and.arrow.right")
                .padding(.bottom, 6)
            Text("Sign out?")
                .lumoStyle(.title)
                .foregroundStyle(LumoColor.textPrimary)
                .accessibilityIdentifier("signOut.title")
            Text("Your creations stay on this phone. Your credits and plan stay in your Apple account: sign in again to get them back. You'll continue as a guest.")
                .lumoStyle(.body)
                .foregroundStyle(LumoColor.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 8)
            DestructiveButton(title: "Sign out", solid: true, action: onSignOut)
                .accessibilityIdentifier("signOut.confirm")
            GlassButton(title: "Cancel", action: onCancel)
                .accessibilityIdentifier("signOut.cancel")
        }
        .padding(.horizontal, LumoSpacing.textMargin)
        .padding(.top, 34)
        .frame(maxHeight: .infinity, alignment: .top)
        .lumoSheet(height: 420)
    }
}

#if DEBUG
#Preview("Keep credits") {
    Color.black.sheet(isPresented: .constant(true)) { KeepCreditsSheet(onDone: { _ in }) }
        .environment(BackendSession(mockWith: CreditStore(defaults: nil)))
}

#Preview("Sign out") {
    Color.black.sheet(isPresented: .constant(true)) { SignOutSheet(onSignOut: {}, onCancel: {}) }
}

#endif

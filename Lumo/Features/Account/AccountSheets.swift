import SwiftUI

/// "Keep your credits safe": after a guest buys a credit pack or the starter pack (once per purchase). Dismissible.
struct KeepCreditsSheet: View {
    let onDone: (_ signedIn: Bool) -> Void

    @State private var failed = false

    var body: some View {
        VStack(spacing: 12) {
            SheetIcon(systemImage: "lock.shield")
                .padding(.bottom, 6)
            Text("Keep your credits safe")
                .lumoStyle(.title)
                .foregroundStyle(LumoColor.textPrimary)
                .accessibilityIdentifier("keepCredits.title")
            Text("Sign in with Apple so your credits, plan and creations stay with you if you change or reset your phone.")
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
            Text("Your creations and credits stay in your account. This phone's copy is removed and you'll continue as a guest. Sign in again to bring everything back.")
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

/// Creations, guests only: "Sign in to back up your creations". Dismissed, it comes back after 7 days.
struct BackupBanner: View {
    let onDismiss: () -> Void
    var onSignedIn: () -> Void = {}
    var onFailed: () -> Void = {}

    static let dismissedKey = "creations.backupBannerDismissedAt"
    static let snooze: TimeInterval = 7 * 24 * 3600

    static func isVisible(isGuest: Bool, defaults: UserDefaults = .standard, now: Date = Date()) -> Bool {
        guard isGuest else { return false }
        let dismissed = defaults.double(forKey: dismissedKey)
        return dismissed == 0 || now.timeIntervalSince1970 - dismissed >= snooze
    }

    static func dismiss(defaults: UserDefaults = .standard, now: Date = Date()) {
        defaults.set(now.timeIntervalSince1970, forKey: dismissedKey)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "icloud.and.arrow.up")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(LumoColor.textPrimary)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(LumoColor.glassFillStrong))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Sign in to back up your creations")
                        .lumoStyle(.headline)
                        .foregroundStyle(LumoColor.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Saved on this phone only")
                        .lumoStyle(.subhead)
                        .foregroundStyle(LumoColor.textSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("creations.backupBanner")
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(LumoColor.textSecondary)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(LumoColor.glassFill))
                        .frame(width: LumoMetrics.minTapTarget, height: LumoMetrics.minTapTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressableButtonStyle())
                .padding(.top, -8)
                .padding(.trailing, -8)
                .accessibilityLabel("Dismiss")
                .accessibilityIdentifier("creations.backupBanner.dismiss")
            }
            AppleSignInButton(identifier: "creations.backupBanner.signIn") { outcome in
                if outcome == .signedIn { onSignedIn() } else if outcome == .failed { onFailed() }
            }
        }
        .padding(16)
        .glassBackground(cornerRadius: LumoRadius.card)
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

#Preview("Backup banner") {
    BackupBanner(onDismiss: {})
        .padding()
        .background(LumoColor.background)
        .environment(BackendSession(mockWith: CreditStore(defaults: nil)))
}
#endif

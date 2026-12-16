import SwiftUI

/// "Guest · Saved on this phone only" with Apple's Sign in with Apple button.
struct GuestCard: View {
    let onOutcome: (AppleSignInButton.Outcome) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            AccountHeader(systemImage: "person", title: "Guest", subtitle: "Saved on this phone only")
                .accessibilityIdentifier("profile.guest")
            Text("Sign in to keep your credits and plan if you change or reset your phone.")
                .lumoStyle(.bodyLarge)
                .foregroundStyle(LumoColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 14)
            AppleSignInButton(identifier: "profile.apple", onFinish: onOutcome)
                .padding(.top, 18)
        }
        .padding(18)
        .glassBackground(cornerRadius: LumoRadius.card)
    }
}

/// Signed in: name (from Apple's first sign-in) and email, "Signed in with Apple" (protects credits and plan; the
/// creations stay on this phone), and Sign out.
struct SignedInCard: View {
    let name: String?
    let email: String?
    let onSignOut: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            AccountHeader(systemImage: "apple.logo", title: title, subtitle: subtitle)
                .accessibilityIdentifier("profile.account")
            HStack(spacing: 8) {
                Image(systemName: "checkmark.shield")
                    .font(.system(size: 14, weight: .medium))
                Text("Signed in with Apple")
                    .lumoStyle(.subhead)
            }
            .foregroundStyle(LumoColor.textSecondary)
            .padding(.top, 14)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("profile.signedInWith")
            GlassButton(title: "Sign out", height: 48, action: onSignOut)
                .accessibilityIdentifier("profile.signOut")
                .padding(.top, 16)
        }
        .padding(18)
        .glassBackground(cornerRadius: LumoRadius.card)
    }

    private var title: String {
        if let name, !name.isEmpty { return name }
        return "Apple account"
    }

    private var subtitle: String { email ?? "Signed in with Apple" }
}

private struct AccountHeader: View {
    let systemImage: String
    let title: String
    let subtitle: String

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: systemImage)
                .font(.system(size: 22, weight: .regular))
                .foregroundStyle(LumoColor.textPrimary)
                .frame(width: 54, height: 54)
                .glassBackground(in: Circle(), strong: true)
                .overlay(Circle().strokeBorder(LumoColor.glassStroke, lineWidth: 1))
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .lumoStyle(.sectionTitle)
                    .foregroundStyle(LumoColor.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text(subtitle)
                    .lumoStyle(.bodyLarge)
                    .foregroundStyle(LumoColor.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

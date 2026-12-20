import SwiftUI

/// The consent text (Apple guideline 5.1.2(i)), shared by the consent sheet and Profile → Privacy. Changing it means
/// bumping `AIConsent.currentVersion` (everyone is asked again).
enum AIConsentText {
    static let title = "Your photo and AI"
    static let points: [(icon: String, text: String)] = [
        ("sparkles", "To create your look, your photo is sent to Google's AI (Gemini)."),
        ("trash", "Your photo is deleted from our servers right after processing."),
        ("clock", "Results are kept on our servers for \(AppConfig.retentionText) so they reach your phone, then deleted."),
        ("iphone", "Created images are saved only on your phone."),
    ]
}

/// The consent points with icons, and the Privacy Policy link.
private struct ConsentPoints: View {
    let onPrivacy: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(AIConsentText.points, id: \.text) { point in
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: point.icon)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(LumoColor.textPrimary)
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(LumoColor.glassFillStrong))
                    Text(point.text)
                        .lumoStyle(.body)
                        .foregroundStyle(LumoColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 5)
                }
                .accessibilityElement(children: .combine)
            }
            Button("Privacy Policy", action: onPrivacy)
                .font(LumoTextStyle.headline.font)
                .foregroundStyle(LumoColor.textPrimary)
                .underline()
                .frame(minHeight: LumoMetrics.minTapTarget)
                .padding(.leading, 44)
                .accessibilityIdentifier("consent.privacy")
        }
    }
}

/// Shown once before the first photo is sent for an AI look: Agree runs the waiting action, Not now drops it.
struct AIConsentSheet: View {
    let onAgree: () -> Void
    let onNotNow: () -> Void

    @State private var page: WebPage?

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 12) {
                    SheetIcon(systemImage: "wand.and.stars")
                        .padding(.bottom, 6)
                    Text(AIConsentText.title)
                        .lumoStyle(.title)
                        .foregroundStyle(LumoColor.textPrimary)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("consent.title")
                    ConsentPoints { page = .privacy }
                        .padding(.top, 8)
                }
                .padding(.top, 34)
            }
            .scrollBounceBehavior(.basedOnSize)
            VStack(spacing: 12) {
                PrimaryButton(title: "Agree", action: onAgree)
                    .accessibilityIdentifier("consent.agree")
                GlassButton(title: "Not now", action: onNotNow)
                    .accessibilityIdentifier("consent.notNow")
            }
            .padding(.top, 12)
            .padding(.bottom, 8)
        }
        .padding(.horizontal, LumoSpacing.textMargin)
        .lumoSheet(height: 600)
        .interactiveDismissDisabled()
        .safariSheet($page)
    }
}

/// Profile → Account & data → AI photo consent: the same text, the Privacy Policy link, when consent was given, and
/// Withdraw consent.
struct AIPrivacySheet: View {
    let onClose: () -> Void

    @Environment(AIConsent.self) private var consent
    @State private var page: WebPage?

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 12) {
                    SheetIcon(systemImage: "hand.raised")
                        .padding(.bottom, 6)
                    Text(AIConsentText.title)
                        .lumoStyle(.title)
                        .foregroundStyle(LumoColor.textPrimary)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("privacy.title")
                    ConsentPoints { page = .privacy }
                        .padding(.top, 8)
                    Text(statusLine)
                        .lumoStyle(.subhead)
                        .foregroundStyle(LumoColor.textTertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("privacy.status")
                }
                .padding(.top, 34)
            }
            .scrollBounceBehavior(.basedOnSize)
            VStack(spacing: 12) {
                if consent.isGiven {
                    DestructiveButton(title: "Withdraw consent") { consent.withdraw() }
                        .accessibilityIdentifier("privacy.withdraw")
                }
                GlassButton(title: "Done", action: onClose)
                    .accessibilityIdentifier("privacy.done")
            }
            .padding(.top, 12)
            .padding(.bottom, 8)
        }
        .padding(.horizontal, LumoSpacing.textMargin)
        .lumoSheet(height: 640)
        .safariSheet($page)
    }

    private var statusLine: String {
        guard consent.isGiven, let date = consent.agreedAt else {
            return "You haven't agreed yet. We'll ask before your next AI look."
        }
        return "You agreed on \(date.formatted(date: .abbreviated, time: .omitted)). AI looks ask again after you withdraw."
    }
}

#if DEBUG
#Preview("Consent") {
    Color.black.sheet(isPresented: .constant(true)) { AIConsentSheet(onAgree: {}, onNotNow: {}) }
}

#Preview("Privacy") {
    Color.black.sheet(isPresented: .constant(true)) { AIPrivacySheet(onClose: {}) }
        .environment(AIConsent(defaults: nil))
}
#endif

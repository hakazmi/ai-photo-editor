import SwiftUI

/// First launch: a before/after hero, "Become any aesthetic", Continue → the paywall. Shown once.
struct OnboardingView: View {
    let onContinue: () -> Void

    @State private var page: WebPage?
    private let look = CatalogStore.shared.looks.first(where: \.isFeatured) ?? CatalogStore.shared.looks.first

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            hero
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .topLeading) {
                    Text(AppConfig.appName)
                        .lumoStyle(.wordmark)
                        .foregroundStyle(LumoColor.textPrimary)
                        .shadow(color: LumoColor.shadow, radius: 8)
                        .padding(.leading, LumoSpacing.textMargin)
                        .padding(.top, 8)
                }

            VStack(alignment: .leading, spacing: 12) {
                Text("Become any aesthetic")
                    .lumoStyle(.display)
                    .foregroundStyle(LumoColor.textPrimary)
                    .minimumScaleFactor(0.8)
                    .lineLimit(2)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier("onboarding.title")
                Text("Pick a look, add a selfie and get a photo worth posting in seconds.")
                    .lumoStyle(.bodyLarge)
                    .foregroundStyle(LumoColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, LumoSpacing.textMargin + 4)
            .padding(.top, -8)

            PrimaryButton(title: "Continue", action: onContinue)
                .padding(.horizontal, LumoSpacing.textMargin + 4)
                .padding(.top, 26)
                .accessibilityIdentifier("onboarding.continue")

            legal
                .frame(maxWidth: .infinity)
                .padding(.top, 14)
                .padding(.bottom, 8)
        }
        .background(LumoColor.background.ignoresSafeArea())
        .safariSheet($page)
    }

    /// Full-bleed before/after photo from the top of the screen, fading into the background at the bottom.
    @ViewBuilder
    private var hero: some View {
        if let look {
            GeometryReader { proxy in
                let size = CGSize(width: proxy.size.width, height: proxy.size.height + proxy.safeAreaInsets.top)
                LookImageReader(look: look, gender: .women, side: .before, size: size) { before in
                    LookImageReader(look: look, gender: .women, side: .after, size: size) { after in
                        HeroSweep(before: before, after: after, isActive: !DebugLaunch.reduceMotion,
                                  tagInset: 14, tagEdge: .bottom, tagExtraBottom: size.height * 0.2)
                    }
                }
                .overlay {
                    LinearGradient(stops: [.init(color: LumoColor.background.opacity(0), location: 0.62),
                                           .init(color: LumoColor.background, location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                        .allowsHitTesting(false)
                }
                .ignoresSafeArea(edges: .top)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(look.title(for: .women)) example, before and after")
            .accessibilityAddTraits(.isImage)
        } else {
            Color.clear
        }
    }

    /// "By continuing you agree to our Terms and Privacy Policy" with both as in-app links.
    private var legal: some View {
        var text = AttributedString("By continuing you agree to our ")
        var terms = AttributedString("Terms")
        terms.link = AppConfig.termsURL
        terms.underlineStyle = .single
        var privacy = AttributedString("Privacy Policy")
        privacy.link = AppConfig.privacyURL
        privacy.underlineStyle = .single
        text += terms + AttributedString(" and ") + privacy
        return Text(text)
            .lumoStyle(.caption)
            .foregroundStyle(LumoColor.textTertiary)
            .tint(LumoColor.textSecondary)
            .multilineTextAlignment(.center)
            .padding(.horizontal, LumoSpacing.textMargin)
            .environment(\.openURL, OpenURLAction { url in
                page = WebPage(url: url)
                return .handled
            })
            .accessibilityIdentifier("onboarding.legal")
    }
}

/// The once-only onboarding flag.
enum Onboarding {
    static let doneKey = "onboarding.done"

    /// True on first launch (DEBUG: `-screen onboarding` or `-resetOnboarding`; other `-screen` launches skip it).
    @MainActor
    static func isNeeded(defaults: UserDefaults = .standard) -> Bool {
        #if DEBUG
        if DebugLaunch.flag("resetOnboarding") { defaults.set(false, forKey: doneKey) }
        if DebugLaunch.screen == .onboarding { return true }
        if DebugLaunch.screen != nil { return false }
        #endif
        return !defaults.bool(forKey: doneKey)
    }

    static func markDone(defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: doneKey)
    }
}

#if DEBUG
#Preview {
    OnboardingView {}
}
#endif

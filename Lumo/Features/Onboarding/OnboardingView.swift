import SwiftUI

/// First launch: a before/after hero, "Become any aesthetic", Continue → "Show me looks for" (Women / Men / Both) →
/// Continue → the paywall. Shown once. The answer is Home's starting gender filter (Both = All).
struct OnboardingView: View {
    let onContinue: (GenderOption) -> Void

    private enum Step { case intro, gender }

    /// DEBUG `-onboardingGender` (with `-screen onboarding`) opens on the gender step.
    @State private var step = DebugLaunch.flag("onboardingGender") ? Step.gender : .intro
    @State private var choice = GenderOption.all
    @State private var page: WebPage?
    private let look = CatalogStore.shared.looks.first(where: \.isFeatured) ?? CatalogStore.shared.looks.first

    /// The hero follows the answer: the men's pair for Men, else the women's.
    private var heroGender: LookGender { choice == .men ? .men : .women }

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

            Group {
                switch step {
                case .intro: intro
                case .gender: genderStep
                }
            }
            .transition(.opacity)
        }
        .background(LumoColor.background.ignoresSafeArea())
        .safariSheet($page)
        .sensoryFeedback(.selection, trigger: choice)
    }

    @ViewBuilder
    private var intro: some View {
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

        PrimaryButton(title: "Continue") {
            withAnimation(.easeInOut(duration: 0.3)) { step = .gender }
        }
        .padding(.horizontal, LumoSpacing.textMargin + 4)
        .padding(.top, 26)
        .accessibilityIdentifier("onboarding.continue")

        legal
            .frame(maxWidth: .infinity)
            .padding(.top, 14)
            .padding(.bottom, 8)
    }

    /// "Show me looks for": Women / Men / Both as choice rows (radio + selection ring), Both preselected.
    @ViewBuilder
    private var genderStep: some View {
        Text("Show me looks for")
            .lumoStyle(.display)
            .foregroundStyle(LumoColor.textPrimary)
            .minimumScaleFactor(0.8)
            .lineLimit(1)
            .padding(.horizontal, LumoSpacing.textMargin + 4)
            .padding(.top, -8)
            .accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("onboarding.gender.title")

        VStack(spacing: 10) {
            GenderChoiceRow(title: "Women", id: "women", isSelected: choice == .women) { choice = .women }
            GenderChoiceRow(title: "Men", id: "men", isSelected: choice == .men) { choice = .men }
            GenderChoiceRow(title: "Both", id: "both", isSelected: choice == .all) { choice = .all }
        }
        .padding(.horizontal, LumoSpacing.textMargin + 4)
        .padding(.top, 18)

        PrimaryButton(title: "Continue") { onContinue(choice) }
            .padding(.horizontal, LumoSpacing.textMargin + 4)
            .padding(.top, 22)
            .padding(.bottom, 8)
            .accessibilityIdentifier("onboarding.gender.continue")
    }

    /// Full-bleed before/after photo from the top of the screen, fading into the background at the bottom.
    @ViewBuilder
    private var hero: some View {
        if let look {
            GeometryReader { proxy in
                let size = CGSize(width: proxy.size.width, height: proxy.size.height + proxy.safeAreaInsets.top)
                LookImageReader(look: look, gender: heroGender, side: .before, size: size) { before in
                    LookImageReader(look: look, gender: heroGender, side: .after, size: size) { after in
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
            .id(heroGender)
            .transition(.opacity)
            .animation(.easeInOut(duration: 0.3), value: heroGender)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(look.title(for: heroGender)) example, before and after")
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

/// One answer of "Show me looks for": radio, title; glass row with the iridescent ring when selected.
private struct GenderChoiceRow: View {
    let title: String
    let id: String
    let isSelected: Bool
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 12) {
                RadioMark(isSelected: isSelected)
                Text(title).lumoStyle(.headline)
                Spacer(minLength: 0)
            }
            .foregroundStyle(LumoColor.textPrimary)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, minHeight: 54)
            .glassBackground(cornerRadius: LumoRadius.plan, strong: isSelected)
            .selectionRing(isSelected, cornerRadius: LumoRadius.plan)
            .contentShape(RoundedRectangle(cornerRadius: LumoRadius.plan, style: .continuous))
        }
        .buttonStyle(PressableButtonStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("onboarding.gender.\(id)")
    }
}

/// The once-only onboarding flag.
enum Onboarding {
    static let doneKey = "onboarding.done"

    /// True on first launch (DEBUG: `-screen onboarding` or `-resetOnboarding`; other `-screen` launches skip it).
    @MainActor
    static func isNeeded(defaults: UserDefaults = .standard) -> Bool {
        #if DEBUG
        if DebugLaunch.flag("resetOnboarding") || DebugLaunch.flag("simulateReinstall") { defaults.set(false, forKey: doneKey) }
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
    OnboardingView { _ in }
}
#endif

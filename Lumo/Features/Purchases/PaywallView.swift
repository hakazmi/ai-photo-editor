import SwiftUI

/// The paywall: "Unlock more looks". No plan: Gold (pre-selected, Best value) and Plus; Plus: Gold as an upgrade;
/// Gold: credit packs only. Credit packs: Starter Pack (while available) and 40 Credits. Prices from the store only.
/// One button for the selection; renewal terms, Restore Purchases, Terms of Use and Privacy Policy under it (App
/// Review); the close button is always visible. Credits come from the server (`/v1/me`) after a purchase.
struct PaywallView: View {
    /// `purchased`: something was bought and the account shows it (continue what needed the credits).
    let onClose: (_ purchased: Bool) -> Void

    @Environment(RevenueCatPurchases.self) private var store
    @State private var selected: StorePackage?
    @State private var page: WebPage?
    @State private var successTrigger = 0
    @Environment(\.dynamicTypeSize) private var typeSize

    private var state: PaywallState { store.paywall }
    private var selection: StorePackage? { state.validSelection(selected) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                header
                if let line = state.currentPlanLine {
                    CurrentPlanCard(line: line) { Task { await store.manageSubscriptions() } }
                }
                if store.items.isEmpty {
                    loadingPrices
                } else {
                    ForEach(state.plans) { item in
                        PaywallOptionCard(item: item, isSelected: selection == item.package,
                                          badge: item.package == .gold ? "Best value" : nil) { selected = item.package }
                    }
                    if !state.packs.isEmpty {
                        Text("Credit packs")
                            .lumoStyle(.headline)
                            .foregroundStyle(LumoColor.textSecondary)
                            .accessibilityAddTraits(.isHeader)
                            .padding(.top, state.plans.isEmpty ? 0 : 10)
                        ForEach(state.packs) { item in
                            PaywallOptionCard(item: item, isSelected: selection == item.package, compact: true) {
                                selected = item.package
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, LumoSpacing.textMargin)
            .padding(.top, 64)
            .padding(.bottom, 16)
            // Accessibility text sizes: the button, terms and links scroll with the plans (pinned, they'd cover them).
            if typeSize.isAccessibilitySize { bottomBar }
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !typeSize.isAccessibilitySize { bottomBar }
        }
        .background(LumoColor.background.ignoresSafeArea())
        .overlay(alignment: .topTrailing) {
            GlassIconButton(systemImage: "xmark", accessibilityLabel: "Close") { onClose(false) }
                .padding(.trailing, LumoSpacing.textMargin)
                .padding(.top, 8)
                .accessibilityIdentifier("paywall.close")
        }
        .sensoryFeedback(.success, trigger: successTrigger)
        .safariSheet($page)
        .task {
            store.status = nil
            await store.foregroundRefresh()
            #if DEBUG
            if DebugLaunch.flag("paywallUpdating") { store.debugShowUpdating() }
            #endif
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(PaywallText.title)
                .lumoStyle(.display)
                .foregroundStyle(LumoColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("paywall.title")
            Text(PaywallText.subtitle)
                .lumoStyle(.bodyLarge)
                .foregroundStyle(LumoColor.textSecondary)
                .accessibilityIdentifier("paywall.subtitle")
        }
        .padding(.bottom, 8)
    }

    private var loadingPrices: some View {
        HStack(spacing: 10) {
            ProgressView().tint(LumoColor.textSecondary)
            Text("Loading prices…").lumoStyle(.subhead).foregroundStyle(LumoColor.textTertiary)
        }
        .frame(maxWidth: .infinity, minHeight: 120)
        .task { await store.loadItems() }
    }

    /// Button, status, terms and links: pinned to the bottom so they stay visible.
    private var bottomBar: some View {
        VStack(spacing: 8) {
            if let selection {
                PrimaryButton(title: state.buttonTitle(selection), isLoading: store.isPurchasing) {
                    buy(selection)
                }
                .disabled(store.isRestoring)
                .accessibilityIdentifier("paywall.continue")
            }
            statusLine
            if let selection {
                Text(state.terms(selection))
                    .lumoStyle(.caption)
                    .foregroundStyle(LumoColor.textTertiary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("paywall.finePrint")
            }
            footer
        }
        .padding(.horizontal, LumoSpacing.textMargin)
        .padding(.top, 12)
        .background {
            LinearGradient(stops: [.init(color: LumoColor.background.opacity(0), location: 0),
                                   .init(color: LumoColor.background, location: 0.12)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
        }
    }

    @ViewBuilder
    private var statusLine: some View {
        switch store.status {
        case .info(let text)?:
            Text(text).lumoStyle(.subhead).foregroundStyle(LumoColor.textPrimary)
                .multilineTextAlignment(.center).accessibilityIdentifier("paywall.status")
        case .error(let text)?:
            Text(text).lumoStyle(.subhead).foregroundStyle(LumoColor.destructiveText)
                .multilineTextAlignment(.center).accessibilityIdentifier("paywall.status")
        case .updating?:
            HStack(spacing: 8) {
                ProgressView().tint(LumoColor.textSecondary)
                Text("Updating your credits…").lumoStyle(.subhead).foregroundStyle(LumoColor.textPrimary)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("paywall.status")
        case nil:
            EmptyView()
        }
    }

    private var footer: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 2) { footerLinks }
            VStack(spacing: 0) { footerLinks }
        }
        .lumoStyle(.subhead)
        .foregroundStyle(LumoColor.textTertiary)
    }

    @ViewBuilder
    private var footerLinks: some View {
        if store.isRestoring {
            ProgressView().tint(LumoColor.textSecondary).frame(width: 120, height: LumoMetrics.minTapTarget)
        } else {
            footerLink("Restore Purchases") { Task { await store.restore() } }
                .accessibilityIdentifier("paywall.restore")
        }
        footerLink("Terms of Use") { page = .terms }.accessibilityIdentifier("paywall.terms")
        footerLink("Privacy Policy") { page = .privacy }.accessibilityIdentifier("paywall.privacy")
    }

    private func footerLink(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .padding(.horizontal, 8)
            .frame(minHeight: LumoMetrics.minTapTarget)
            .contentShape(Rectangle())
    }

    private func buy(_ package: StorePackage) {
        Task {
            if await store.purchase(package) == .completed {
                successTrigger += 1
                onClose(true)
            }
        }
    }
}

#if DEBUG
#Preview {
    PaywallView { _ in }
        .previewStores(credits: 0)
}
#endif

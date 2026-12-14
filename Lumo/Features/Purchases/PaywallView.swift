import SwiftUI

/// "Unlock every look": the weekly plans (Gold preselected), Restore / Terms / Privacy. The close button appears
/// after 2 s; the first close offers the Starter pack (unless bought) over the dimmed paywall.
struct PaywallView: View {
    /// `purchased`: a plan or the starter pack was bought.
    let onClose: (_ purchased: Bool) -> Void
    /// DEBUG `-screen starter`: open with the Starter pack offer showing.
    var showsStarterImmediately = false

    @Environment(PurchaseStore.self) private var purchases
    @State private var selected: PlanTier = DebugLaunch.value(for: "selectPlan") == "plus" ? .plus : .gold
    @State private var showsClose = false
    @State private var isPurchasing = false
    @State private var isRestoring = false
    @State private var isShowingStarter = false
    @State private var starterPurchased = false
    @State private var toast: ToastMessage?
    @State private var successTrigger = 0
    @State private var page: WebPage?

    var body: some View {
        GeometryReader { proxy in
            content(heroHeight: proxy.size.height < 700 ? 200 : 300)
        }
    }

    private func content(heroHeight: CGFloat) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                PaywallHero(height: heroHeight)

                VStack(alignment: .leading, spacing: 6) {
                    Text("LUMO PRO")
                        .lumoStyle(.micro)
                        .foregroundStyle(LumoColor.textSecondary)
                    Text("Unlock every look")
                        .lumoStyle(.display)
                        .foregroundStyle(LumoColor.textPrimary)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("paywall.title")
                }
                .padding(.horizontal, LumoSpacing.textMargin)
                .padding(.top, -28)   // over the hero's fade

                VStack(alignment: .leading, spacing: 9) {
                    BenefitRow(text: "Daily credits, refilled every day")
                    BenefitRow(text: "Every template and effect")
                    BenefitRow(text: "New looks every week")
                }
                .padding(.horizontal, LumoSpacing.textMargin + 2)
                .padding(.top, 18)

                VStack(spacing: 10) {
                    ForEach([PlanTier.plus, .gold], id: \.self) { tier in
                        if let product = purchases.plan(tier) {
                            PlanCard(product: product, isSelected: selected == tier) { selected = tier }
                        }
                    }
                }
                .padding(.horizontal, LumoSpacing.textMargin)
                .padding(.top, 24)
            }
            .padding(.bottom, 16)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
        .ignoresSafeArea(edges: .top)
        .safeAreaInset(edge: .bottom, spacing: 0) { bottomBar }
        .background(LumoColor.background.ignoresSafeArea())
        .overlay(alignment: .topTrailing) {
            GlassIconButton(systemImage: "xmark", accessibilityLabel: "Close") { close() }
                .padding(.trailing, LumoSpacing.textMargin)
                .padding(.top, 8)
                .opacity(showsClose ? 1 : 0)
                .allowsHitTesting(showsClose)
                .accessibilityHidden(!showsClose)
                .accessibilityIdentifier("paywall.close")
        }
        .overlay {
            LumoColor.sheetDim.ignoresSafeArea()
                .opacity(isShowingStarter ? 1 : 0)
                .animation(.easeInOut(duration: 0.25), value: isShowingStarter)
                .allowsHitTesting(false)
        }
        .lumoToast($toast)
        .sensoryFeedback(.success, trigger: successTrigger)
        .sheet(isPresented: $isShowingStarter, onDismiss: { onClose(starterPurchased) }) {
            StarterPackSheet { purchased in
                starterPurchased = purchased
                isShowingStarter = false
            }
        }
        .safariSheet($page)
        .task {
            if showsStarterImmediately { openStarter() }
            try? await Task.sleep(for: .seconds(2))
            withAnimation(.easeOut(duration: 0.3)) { showsClose = true }
        }
    }

    private var finePrint: String {
        guard let product = purchases.plan(selected) else { return "Cancel anytime." }
        let intro = product.introDisplayPrice ?? product.displayPrice
        return "First week \(intro), then \(product.displayPrice)/week. Cancel anytime."
    }

    /// CTA, fine print and links: pinned to the bottom so they stay visible on every screen size.
    private var bottomBar: some View {
        VStack(spacing: 0) {
            PrimaryButton(title: "Continue with \(selected.name)", isLoading: isPurchasing) { buy(selected.productId) }
                .accessibilityIdentifier("paywall.continue")
            Text(finePrint)
                .lumoStyle(.subhead)
                .foregroundStyle(LumoColor.textTertiary)
                .multilineTextAlignment(.center)
                .padding(.top, 12)
                .accessibilityIdentifier("paywall.finePrint")
            footer
        }
        .padding(.horizontal, LumoSpacing.textMargin)
        .padding(.top, 12)
        .background {
            LinearGradient(stops: [.init(color: LumoColor.background.opacity(0), location: 0),
                                   .init(color: LumoColor.background, location: 0.18)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
        }
    }

    private var footer: some View {
        HStack(spacing: 4) {
            Group {
                if isRestoring {
                    ProgressView().tint(LumoColor.textSecondary).frame(width: 64)
                } else {
                    footerLink("Restore") { restore() }.accessibilityIdentifier("paywall.restore")
                }
                footerLink("Terms") { page = .terms }
                footerLink("Privacy") { page = .privacy }
            }
            .lumoStyle(.subhead)
            .foregroundStyle(LumoColor.textTertiary)
        }
        .frame(height: 36)
    }

    private func footerLink(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .padding(.horizontal, 8)
            .frame(minHeight: LumoMetrics.minTapTarget)
            .contentShape(Rectangle())
    }

    // MARK: Actions

    private func close() {
        if purchases.shouldOfferStarter { openStarter() } else { onClose(false) }
    }

    private func openStarter() {
        purchases.markStarterOffered()
        isShowingStarter = true
    }

    private func buy(_ productId: String) {
        isPurchasing = true
        Task {
            defer { isPurchasing = false }
            do {
                guard try await purchases.buy(productId) else { return }   // cancelled: nothing
                successTrigger += 1
                toast = ToastMessage(text: "\(selected.name) is active", systemImage: "checkmark.circle.fill")
                try? await Task.sleep(for: .seconds(1.4))
                onClose(true)
            } catch {
                toast = ToastMessage(text: error.localizedDescription, systemImage: "exclamationmark.circle")
            }
        }
    }

    private func restore() {
        isRestoring = true
        Task {
            defer { isRestoring = false }
            do {
                let restored = try await purchases.restore()
                toast = ToastMessage(text: restored ? "Purchases restored" : "Nothing to restore",
                                     systemImage: restored ? "checkmark.circle.fill" : nil)
            } catch {
                toast = ToastMessage(text: error.localizedDescription, systemImage: "exclamationmark.circle")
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

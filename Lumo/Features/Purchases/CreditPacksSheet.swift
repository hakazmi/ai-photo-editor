import SwiftUI

/// "Get more credits": one-time packs (60 preselected). Without a plan, a link to the paywall.
struct CreditPacksSheet: View {
    /// `purchased`: a pack was bought.
    let onFinish: (_ purchased: Bool) -> Void
    /// "Or get daily credits with Pro".
    let onShowPlans: () -> Void

    @Environment(PurchaseStore.self) private var purchases
    @Environment(CreditStore.self) private var credits
    @State private var selected = ProductID.pack60
    @State private var isPurchasing = false
    @State private var toast: ToastMessage?
    @State private var successTrigger = 0

    private var selectedProduct: PurchaseProduct? { purchases.product(selected) }

    var body: some View {
        VStack(spacing: 0) {
            Text("Get more credits")
                .lumoStyle(.title)
                .foregroundStyle(LumoColor.textPrimary)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("packs.title")
            Text("Credits never expire. Daily credits are used first.")
                .lumoStyle(.body)
                .foregroundStyle(LumoColor.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.top, 8)

            VStack(spacing: 10) {
                ForEach(purchases.creditPacks) { product in
                    PackRow(product: product, isSelected: product.id == selected) { selected = product.id }
                }
            }
            .padding(.top, 20)

            PrimaryButton(title: "Buy \(selectedProduct?.credits ?? 0) credits", isLoading: isPurchasing) { buy() }
                .padding(.top, 20)
                .accessibilityIdentifier("packs.buy")

            if !credits.hasPlan {
                TextLinkButton(title: "Or get daily credits with Pro") { onShowPlans() }
                    .padding(.top, 2)
                    .accessibilityIdentifier("packs.pro")
            }
        }
        .padding(.horizontal, LumoSpacing.textMargin)
        .padding(.top, 30)
        .frame(maxHeight: .infinity, alignment: .top)
        .lumoToast($toast)
        .sensoryFeedback(.success, trigger: successTrigger)
        .lumoSheet(height: credits.hasPlan ? 440 : 480)
    }

    private func buy() {
        guard let product = selectedProduct else { return }
        isPurchasing = true
        Task {
            defer { isPurchasing = false }
            do {
                guard try await purchases.buy(product.id) else { return }
                successTrigger += 1
                toast = ToastMessage(text: "\(product.credits) credits added", systemImage: "checkmark.circle.fill")
                try? await Task.sleep(for: .seconds(1.2))
                onFinish(true)
            } catch {
                toast = ToastMessage(text: error.localizedDescription, systemImage: "exclamationmark.circle")
            }
        }
    }
}

private struct PackRow: View {
    let product: PurchaseProduct
    let isSelected: Bool
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text("\(product.credits) credits")
                            .lumoStyle(.headline)
                        if let tag = product.tag { CardTag(text: tag, iridescent: true) }
                    }
                    Text(product.pricePerCredit)
                        .lumoStyle(.caption)
                        .foregroundStyle(LumoColor.textTertiary)
                }
                Spacer(minLength: 8)
                Text(product.displayPrice)
                    .lumoStyle(.headline)
                    .monospacedDigit()
            }
            .foregroundStyle(LumoColor.textPrimary)
            .padding(.horizontal, 18)
            .frame(height: 68)
            .glassBackground(cornerRadius: LumoRadius.card, strong: isSelected)
            .selectionRing(isSelected)
            .contentShape(RoundedRectangle(cornerRadius: LumoRadius.card, style: .continuous))
        }
        .buttonStyle(PressableButtonStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(product.credits) credits, \(product.displayPrice), \(product.pricePerCredit)\(product.tag.map { ", \($0)" } ?? "")")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("packs.\(product.id)")
    }
}

#if DEBUG
#Preview {
    Color.black.sheet(isPresented: .constant(true)) { CreditPacksSheet(onFinish: { _ in }, onShowPlans: {}) }
        .previewStores(credits: 0)
}
#endif

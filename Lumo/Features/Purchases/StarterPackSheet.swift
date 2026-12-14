import SwiftUI

/// "Not ready for a plan?": the one-time 5-credit pack, offered once over the dimmed paywall.
struct StarterPackSheet: View {
    /// `purchased` false = "No thanks" (both sheets close either way).
    let onFinish: (_ purchased: Bool) -> Void

    @Environment(PurchaseStore.self) private var purchases
    @State private var isPurchasing = false
    @State private var toast: ToastMessage?
    @State private var successTrigger = 0

    var body: some View {
        VStack(spacing: 0) {
            LookFan()
                .padding(.bottom, 24)
            Text("Not ready for a plan?")
                .lumoStyle(.title)
                .foregroundStyle(LumoColor.textPrimary)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("starter.title")
            Text("Try any look with a one-time pack. No subscription.")
                .lumoStyle(.bodyLarge)
                .foregroundStyle(LumoColor.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.top, 8)

            if let product = purchases.product(ProductID.starter) {
                HStack(spacing: 14) {
                    Image(systemName: "sparkle")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(LumoColor.inkOnIridescent)
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(LumoColor.iridescent))
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(product.credits) credits")
                            .lumoStyle(.headline)
                            .foregroundStyle(LumoColor.textPrimary)
                        Text("Use on any look, never expire")
                            .lumoStyle(.subhead)
                            .fixedSize(horizontal: false, vertical: true)
                            .foregroundStyle(LumoColor.textSecondary)
                    }
                    Spacer(minLength: 8)
                    Text(product.displayPrice)
                        .lumoStyle(.price)
                        .monospacedDigit()
                        .foregroundStyle(LumoColor.textPrimary)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 16)
                .glassBackground(cornerRadius: LumoRadius.plan)
                .selectionRing(false, cornerRadius: LumoRadius.plan)
                .accessibilityElement(children: .combine)
                .padding(.top, 22)

                PrimaryButton(title: "Get \(product.credits) credits for \(product.displayPrice)", isLoading: isPurchasing) {
                    buy()
                }
                .padding(.top, 22)
                .accessibilityIdentifier("starter.buy")
            }
            TextLinkButton(title: "No thanks") { onFinish(false) }
                .padding(.top, 4)
                .accessibilityIdentifier("starter.noThanks")
        }
        .padding(.horizontal, LumoSpacing.textMargin)
        .padding(.top, 36)
        .frame(maxHeight: .infinity, alignment: .top)
        .lumoToast($toast)
        .sensoryFeedback(.success, trigger: successTrigger)
        .lumoSheet(height: 500)
    }

    private func buy() {
        isPurchasing = true
        Task {
            defer { isPurchasing = false }
            do {
                guard try await purchases.buy(ProductID.starter) else { return }
                successTrigger += 1
                toast = ToastMessage(text: "5 credits added", systemImage: "checkmark.circle.fill")
                try? await Task.sleep(for: .seconds(1.2))
                onFinish(true)
            } catch {
                toast = ToastMessage(text: error.localizedDescription, systemImage: "exclamationmark.circle")
            }
        }
    }
}

/// Three look photos fanned out (the middle one in front) at the top of the Starter pack sheet.
private struct LookFan: View {
    private static let size = CGSize(width: 78, height: 104)
    private let looks: [Look] = Array(CatalogStore.shared.looks.filter(\.isFeatured).prefix(3))

    var body: some View {
        ZStack {
            ForEach(Array(looks.enumerated()).reversed(), id: \.element.id) { index, look in
                let offset: CGFloat = index == 0 ? 0 : (index == 1 ? -1 : 1)
                LookImageReader(look: look, gender: .women, side: .after, size: Self.size) { image in
                    image.resizable().scaledToFill()
                }
                .frame(width: Self.size.width, height: Self.size.height)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(LumoColor.glassStroke, lineWidth: 1))
                .scaleEffect(index == 0 ? 1.05 : 1)
                .rotationEffect(.degrees(Double(offset) * 8))
                .offset(x: offset * 62, y: abs(offset) * 10)
                .floatingShadow()
                .zIndex(index == 0 ? 1 : 0)
            }
        }
        .frame(height: Self.size.height + 16)
        .accessibilityHidden(true)
    }
}

#if DEBUG
#Preview {
    Color.black.sheet(isPresented: .constant(true)) { StarterPackSheet { _ in } }
        .previewStores(credits: 0)
}
#endif

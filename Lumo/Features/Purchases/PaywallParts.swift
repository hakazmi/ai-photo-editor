import SwiftUI

/// Three of the catalog's featured AFTER photos side by side at the top of the paywall (the middle one wider),
/// bleeding under the status bar and fading into the background.
struct PaywallHero: View {
    /// 300 on regular phones; shorter on small screens so both plans stay above the pinned CTA.
    var height: CGFloat = 300
    private static let spacing: CGFloat = 8
    private let looks: [Look] = Array(CatalogStore.shared.looks.filter(\.isFeatured).prefix(3))

    var body: some View {
        GeometryReader { proxy in
            let available = proxy.size.width - Self.spacing * 4
            let side = (available * 108 / 358).rounded()
            let widths = [side, available - side * 2, side]
            HStack(alignment: .top, spacing: Self.spacing) {
                ForEach(Array(looks.enumerated()), id: \.element.id) { index, look in
                    card(look, size: CGSize(width: widths[index % 3], height: proxy.size.height - (index == 1 ? 0 : 12)))
                }
            }
            .padding(.horizontal, Self.spacing)
        }
        .frame(height: height)
        .overlay {
            LinearGradient(stops: [.init(color: LumoColor.background.opacity(0), location: 0.35),
                                   .init(color: LumoColor.background, location: 0.97)],
                           startPoint: .top, endPoint: .bottom)
        }
        .accessibilityElement()
        .accessibilityLabel("Example looks")
        .accessibilityAddTraits(.isImage)
    }

    private func card(_ look: Look, size: CGSize) -> some View {
        LookImageReader(look: look, gender: .women, side: .after, size: size) { image in
            image.resizable().scaledToFill()
        }
        .frame(width: size.width, height: size.height)
        .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: LumoRadius.card, bottomTrailingRadius: LumoRadius.card,
                                          style: .continuous))
    }
}

/// A benefit line with a lilac check.
struct BenefitRow: View {
    let text: String

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "checkmark")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(LumoColor.iridescentLilac)
                .frame(width: 18)
            Text(text)
                .lumoStyle(.bodyLarge)
                .foregroundStyle(LumoColor.textPrimary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// One weekly plan as a full-width row: radio, name (+ tag), credits a day; first-week price and the weekly price
/// on the right. Selected: iridescent ring.
struct PlanCard: View {
    let product: PurchaseProduct
    let isSelected: Bool
    let onSelect: () -> Void

    private var tier: PlanTier { product.plan ?? .plus }

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 12) {
                RadioMark(isSelected: isSelected)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(tier.name).lumoStyle(.headline).fixedSize()
                        if let tag = product.tag { CardTag(text: tag) }
                    }
                    Text("\(tier.dailyCredits) credits a day")
                        .lumoStyle(.subhead)
                        .foregroundStyle(LumoColor.textSecondary)
                }
                Spacer(minLength: 6)
                VStack(alignment: .trailing, spacing: 3) {
                    Text(product.introDisplayPrice ?? product.displayPrice)
                        .lumoStyle(.price)
                        .monospacedDigit()
                    Text("then \(product.displayPrice)/week")
                        .lumoStyle(.subhead)
                        .foregroundStyle(LumoColor.textSecondary)
                }
                .fixedSize()
            }
            .lineLimit(1)
            .foregroundStyle(LumoColor.textPrimary)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, minHeight: 72)
            .glassBackground(cornerRadius: LumoRadius.plan, strong: isSelected)
            .selectionRing(isSelected, cornerRadius: LumoRadius.plan)
            .contentShape(RoundedRectangle(cornerRadius: LumoRadius.plan, style: .continuous))
        }
        .buttonStyle(PressableButtonStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(tier.name), \(tier.dailyCredits) credits a day, \(product.introDisplayPrice ?? product.displayPrice) first week, then \(product.displayPrice) a week\(product.tag.map { ", \($0.lowercased())" } ?? "")")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("paywall.plan.\(tier.rawValue)")
    }
}

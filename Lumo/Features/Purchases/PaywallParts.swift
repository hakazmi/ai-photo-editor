import SwiftUI

/// A plan or pack on the paywall: radio, name (+ badge), what it gives, and the store's price line. Selected:
/// strong glass + iridescent ring. Text wraps at large Dynamic Type sizes (nothing is truncated).
struct PaywallOptionCard: View {
    let item: StoreItem
    let isSelected: Bool
    var badge: String? = nil
    /// Smaller rows for the credit packs.
    var compact = false
    let onSelect: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    private var priceLine: String { PaywallText.priceLine(item) }
    private var detail: String { PaywallText.detail(item.package) }

    var body: some View {
        Button(action: onSelect) {
            HStack(alignment: .center, spacing: 12) {
                RadioMark(isSelected: isSelected)
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 4) { name; info; price(alignment: .leading) }
                } else {
                    VStack(alignment: .leading, spacing: 3) { name; info }
                    Spacer(minLength: 8)
                    price(alignment: .trailing)
                }
            }
            .foregroundStyle(LumoColor.textPrimary)
            .padding(.horizontal, 16)
            .padding(.vertical, compact ? 10 : 14)
            .frame(maxWidth: .infinity, minHeight: compact ? 60 : 76, alignment: .leading)
            .glassBackground(cornerRadius: LumoRadius.plan, strong: isSelected)
            .selectionRing(isSelected, cornerRadius: LumoRadius.plan)
            .contentShape(RoundedRectangle(cornerRadius: LumoRadius.plan, style: .continuous))
        }
        .buttonStyle(PressableButtonStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier(item.package.plan != nil ? "paywall.plan.\(item.package.plan!.rawValue)"
                                                          : "paywall.pack.\(item.package.rawValue)")
    }

    private var name: some View {
        HStack(spacing: 8) {
            Text(item.package.title).lumoStyle(compact ? .bodyLarge : .headline)
            if let badge { CardTag(text: badge, iridescent: true) }
        }
    }

    private var info: some View {
        Text(detail)
            .lumoStyle(.subhead)
            .foregroundStyle(LumoColor.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func price(alignment: HorizontalAlignment) -> some View {
        let parts = Self.split(priceLine)
        return VStack(alignment: alignment, spacing: 2) {
            Text(parts.main).lumoStyle(compact ? .callout : .price).monospacedDigit()
            if let rest = parts.rest {
                Text(rest).lumoStyle(.caption).foregroundStyle(LumoColor.textSecondary)
            }
        }
        .multilineTextAlignment(alignment == .leading ? .leading : .trailing)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// "$7.99 for the first week, then $11.99/week" → ("$7.99", "for the first week, then $11.99/week"): the price
    /// large, the rest small. A line without an intro stays whole.
    static func split(_ line: String) -> (main: String, rest: String?) {
        guard line.contains(", then "), let range = line.range(of: " for ") else { return (line, nil) }
        return (String(line[..<range.lowerBound]), "for " + line[range.upperBound...])
    }

    private var accessibilityText: String {
        [item.package.title, detail, priceLine, badge?.lowercased()].compactMap { $0 }.joined(separator: ", ")
    }
}

/// "You're on Plus · renews Dec 26" with Manage subscription.
struct CurrentPlanCard: View {
    let line: String
    let onManage: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(line)
                .lumoStyle(.headline)
                .foregroundStyle(LumoColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("paywall.currentPlan")
            GlassButton(title: "Manage subscription", action: onManage)
                .accessibilityIdentifier("paywall.manage")
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassBackground(cornerRadius: LumoRadius.plan)
    }
}

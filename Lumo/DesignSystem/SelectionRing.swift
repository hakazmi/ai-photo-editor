import SwiftUI

extension View {
    /// The selected state of a choice card (plans, packs): a 2pt iridescent ring and a soft glow; unselected
    /// cards get the plain glass hairline.
    func selectionRing(_ isSelected: Bool, cornerRadius: CGFloat = LumoRadius.card) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return overlay {
            if isSelected {
                shape.strokeBorder(LumoColor.iridescent, lineWidth: 2)
            } else {
                shape.strokeBorder(LumoColor.glassStroke, lineWidth: 1)
            }
        }
        .iridescentGlow(isSelected ? 0.22 : 0, radius: 14, y: 4)
        .animation(.easeInOut(duration: 0.2), value: isSelected)
    }
}

/// Small label on a choice card ("BEST VALUE", "Most popular"): glass with white text, or iridescent with ink.
struct CardTag: View {
    let text: String
    var iridescent = false

    var body: some View {
        Text(text)
            .lumoStyle(.tagCompact)
            .foregroundStyle(iridescent ? LumoColor.inkOnIridescent : LumoColor.textPrimary)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 9)
            .frame(height: 22)
            .background {
                if iridescent {
                    Capsule(style: .continuous).fill(LumoColor.iridescent)
                } else {
                    Capsule(style: .continuous).fill(LumoColor.glassFillStrong)
                }
            }
    }
}

/// Radio mark of a choice row: an empty ring, or an iridescent disc with an ink check when selected.
struct RadioMark: View {
    let isSelected: Bool

    var body: some View {
        ZStack {
            if isSelected {
                Circle().fill(LumoColor.iridescent)
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(LumoColor.inkOnIridescent)
            } else {
                Circle().strokeBorder(LumoColor.textTertiary, lineWidth: 1.5)
            }
        }
        .frame(width: 22, height: 22)
        .animation(.easeInOut(duration: 0.2), value: isSelected)
    }
}

#if DEBUG
#Preview("Selection ring") {
    HStack(spacing: 12) {
        VStack(alignment: .leading, spacing: 6) {
            RadioMark(isSelected: false)
            Text("Plus").lumoStyle(.headline)
            Text("5 credits a day").lumoStyle(.caption)
        }
        .frame(maxWidth: .infinity, minHeight: 120, alignment: .topLeading)
        .padding(16)
        .glassBackground(cornerRadius: LumoRadius.card)
        .selectionRing(false)
        VStack(alignment: .leading, spacing: 6) {
            HStack { RadioMark(isSelected: true); CardTag(text: "BEST VALUE") }
            CardTag(text: "Most popular", iridescent: true)
            Text("Gold").lumoStyle(.headline)
            Text("10 credits a day").lumoStyle(.caption)
        }
        .frame(maxWidth: .infinity, minHeight: 120, alignment: .topLeading)
        .padding(16)
        .glassBackground(cornerRadius: LumoRadius.card)
        .selectionRing(true)
    }
    .foregroundStyle(LumoColor.textPrimary)
    .padding()
    .background(LumoColor.background)
}
#endif

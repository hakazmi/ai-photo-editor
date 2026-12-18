import SwiftUI

// MARK: - Chip

enum ChipStyle: CaseIterable {
    /// Plain glass.
    case normal
    /// Iridescent fill, ink text.
    case selected
    /// White fill, ink text.
    case solid
}

struct Chip: View {
    let title: String
    var systemImage: String? = nil
    var style: ChipStyle = .normal
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let systemImage {
                    Image(systemName: systemImage).font(.system(size: 13, weight: .semibold))
                }
                Text(title).lumoStyle(.callout)
            }
            .lineLimit(1)
            .foregroundStyle(style == .normal ? LumoColor.textPrimary : LumoColor.inkOnIridescent)
            .padding(.horizontal, 16)
            .frame(height: LumoMetrics.chipHeight)
            .background { background }
            .contentShape(Capsule())
        }
        .buttonStyle(PressableButtonStyle())
        .accessibilityAddTraits(style == .normal ? [] : .isSelected)
    }

    @ViewBuilder
    private var background: some View {
        let capsule = Capsule(style: .continuous)
        switch style {
        case .normal:
            Color.clear.glassBackground(cornerRadius: LumoRadius.pill)
        case .selected:
            IridescentPill()
        case .solid:
            capsule.fill(LumoColor.textPrimary)
        }
    }
}

// MARK: - Glass segmented control

struct SegmentOption<Value: Hashable>: Identifiable {
    let value: Value
    let title: String
    var subtitle: String? = nil

    var id: Value { value }
}

/// 2- or 3-option segmented control with an animated iridescent pill under the selection.
struct GlassSegmented<Value: Hashable>: View {
    let options: [SegmentOption<Value>]
    @Binding var selection: Value
    /// Total control height. nil = 44 without subtitles, 54 with.
    var height: CGFloat? = nil

    @Namespace private var namespace

    private var hasSubtitles: Bool { options.contains { $0.subtitle != nil } }
    private var segmentHeight: CGFloat { (height ?? (hasSubtitles ? 54 : 44)) - 8 }

    var body: some View {
        HStack(spacing: 4) {
            ForEach(options) { option in
                segment(option)
            }
        }
        .padding(4)
        .glassBackground(cornerRadius: LumoRadius.pill)
        .onAppear {
            assert((2...3).contains(options.count), "GlassSegmented supports 2 or 3 options")
        }
    }

    private func segment(_ option: SegmentOption<Value>) -> some View {
        let isSelected = option.value == selection
        return Button {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) {
                selection = option.value
            }
        } label: {
            VStack(spacing: 1) {
                Text(option.title)
                    .lumoStyle(.callout)
                    .foregroundStyle(isSelected ? LumoColor.inkOnIridescent : LumoColor.textSecondary)
                if let subtitle = option.subtitle {
                    Text(subtitle)
                        .lumoStyle(.segmentSubtitle)
                        .foregroundStyle(isSelected ? LumoColor.inkOnIridescent.opacity(0.65) : LumoColor.textTertiary)
                }
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity)
            .frame(height: segmentHeight)
            .background {
                if isSelected {
                    IridescentPill()
                        .matchedGeometryEffect(id: "segment.selection", in: namespace)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Gender toggle

enum GenderOption: String, CaseIterable, Identifiable {
    case all, women, men

    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: "All"
        case .women: "Women"
        case .men: "Men"
        }
    }

    /// The catalog gender; nil for All (both).
    var lookGender: LookGender? {
        switch self {
        case .all: nil
        case .women: .women
        case .men: .men
        }
    }

    init(_ gender: LookGender) {
        self = gender == .men ? .men : .women
    }
}

/// Compact segmented toggle (All | Women | Men on Home, Women | Men on Look Detail); selected option is a white pill
/// with ink text.
struct GenderToggle: View {
    @Binding var selection: GenderOption
    var options: [GenderOption] = GenderOption.allCases

    @Namespace private var namespace

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options) { option in
                let isSelected = option == selection
                Button {
                    withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                        selection = option
                    }
                } label: {
                    Text(option.title)
                        .lumoStyle(.caption)
                        .foregroundStyle(isSelected ? LumoColor.inkOnIridescent : LumoColor.textSecondary)
                        .padding(.horizontal, 14)
                        .frame(height: 30)
                        .background {
                            if isSelected {
                                Capsule(style: .continuous)
                                    .fill(LumoColor.textPrimary)
                                    .matchedGeometryEffect(id: "gender.selection", in: namespace)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .accessibilityIdentifier("gender.\(option.rawValue)")
            }
        }
        .padding(3)
        .glassBackground(cornerRadius: LumoRadius.pill)
    }
}

#if DEBUG
private struct ChipsPreview: View {
    @State private var quality = "hd"
    @State private var ratio = "3:4"
    @State private var gender = GenderOption.women

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Chip(title: "Normal") {}
                Chip(title: "Selected", style: .selected) {}
                Chip(title: "Solid", style: .solid) {}
            }
            GlassSegmented(options: [
                SegmentOption(value: "1:1", title: "1:1"),
                SegmentOption(value: "3:4", title: "3:4"),
                SegmentOption(value: "9:16", title: "9:16"),
            ], selection: $ratio)
            GlassSegmented(options: [
                SegmentOption(value: "std", title: "Standard", subtitle: "1 credit"),
                SegmentOption(value: "hd", title: "HD", subtitle: "2 credits"),
            ], selection: $quality)
            GenderToggle(selection: $gender)
            GenderToggle(selection: $gender, options: [.women, .men])
        }
        .padding(LumoSpacing.cardMargin)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LumoColor.background)
    }
}

#Preview("Chips & segmented") { ChipsPreview() }
#endif

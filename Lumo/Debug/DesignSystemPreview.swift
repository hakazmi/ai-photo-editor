#if DEBUG
import SwiftUI

/// Every design-system component in all states on one scrolling screen.
/// Opened by long-pressing the AI Create tab in DEBUG builds.
struct DesignSystemPreview: View {
    @Environment(\.dismiss) private var dismiss

    @State private var ratio = "3:4"
    @State private var quality = "hd"
    @State private var gender = GenderOption.women
    @State private var tab = LumoTab.aiCreate
    @State private var credits = 128

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    section(.colours, "Colours") { colours }
                    section(.typography, "Typography · Geist \(LumoFont.isGeistAvailable ? "loaded" : "missing – system fallback")") { typography }
                    section(.glass, "Glass") { glass }
                    section(.buttons, "Buttons") { buttons }
                    section(.chips, "Chips") { chips }
                    section(.segmented, "Segmented") { segmented }
                    section(.gender, "Gender toggle") { GenderToggle(selection: $gender) }
                    section(.credits, "Credit pill") { creditPill }
                    section(.tabBar, "Tab bar") { tabBars }
                    section(.photoCards, "Photo cards") { photoCards }
                }
                .padding(.horizontal, LumoSpacing.cardMargin)
                .padding(.top, 8)
                .padding(.bottom, 40)
            }
            .scrollIndicators(.hidden)
            .safeAreaInset(edge: .top, spacing: 0) { header }
            .onAppear {
                if let section = DebugLaunch.section.flatMap(Section.init(rawValue:)) {
                    proxy.scrollTo(section, anchor: .top)
                }
            }
        }
        .background(LumoColor.background.ignoresSafeArea())
    }

    /// Pinned title bar; scrolling content fades out underneath it.
    private var header: some View {
        HStack(alignment: .center) {
            Text("Design System")
                .lumoStyle(.title)
                .foregroundStyle(LumoColor.textPrimary)
            Spacer()
            GlassIconButton(systemImage: "xmark", accessibilityLabel: "Close design system") { dismiss() }
        }
        .padding(.leading, LumoSpacing.textMargin)
        .padding(.trailing, LumoSpacing.cardMargin)
        .padding(.vertical, 8)
        .background {
            LinearGradient(
                colors: [LumoColor.background, LumoColor.background.opacity(0.94), LumoColor.background.opacity(0)],
                startPoint: .top,
                endPoint: .bottom
            )
            .padding(.bottom, -16)
            .ignoresSafeArea(edges: .top)
        }
    }

    // MARK: Sections

    /// Section ids, also usable as `-section <id>` launch arguments.
    enum Section: String {
        case colours, typography, glass, buttons, chips, segmented, gender, credits, tabBar, photoCards
    }

    private func section<Content: View>(
        _ id: Section, _ title: String, @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title)
                .padding(.horizontal, LumoSpacing.textMargin - LumoSpacing.cardMargin)
            content()
        }
        .padding(.top, 8)
        .id(id)
    }

    private var colours: some View {
        let swatches: [(String, AnyShapeStyle)] = [
            ("background", AnyShapeStyle(LumoColor.background)),
            ("textPrimary", AnyShapeStyle(LumoColor.textPrimary)),
            ("textSecondary", AnyShapeStyle(LumoColor.textSecondary)),
            ("textTertiary", AnyShapeStyle(LumoColor.textTertiary)),
            ("glassFill", AnyShapeStyle(LumoColor.glassFill)),
            ("glassFillStrong", AnyShapeStyle(LumoColor.glassFillStrong)),
            ("glassStroke", AnyShapeStyle(LumoColor.glassStroke)),
            ("glassHighlight", AnyShapeStyle(LumoColor.glassHighlight)),
            ("iridescent", AnyShapeStyle(LumoColor.iridescent)),
            ("ink", AnyShapeStyle(LumoColor.inkOnIridescent)),
            ("destructive", AnyShapeStyle(LumoColor.destructive)),
            ("destructiveText", AnyShapeStyle(LumoColor.destructiveText)),
            ("success", AnyShapeStyle(LumoColor.success)),
        ]
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
            ForEach(swatches, id: \.0) { name, style in
                VStack(alignment: .leading, spacing: 6) {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(style)
                        .frame(height: 48)
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(LumoColor.glassStroke))
                    Text(name).lumoStyle(.caption).foregroundStyle(LumoColor.textSecondary).lineLimit(1)
                }
            }
        }
    }

    private var typography: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Display 32").lumoStyle(.display)
            Text("Title 24").lumoStyle(.title)
            Text("Headline 17").lumoStyle(.headline)
            Text("Body 15 – the quick brown fox jumps over the lazy dog.").lumoStyle(.body)
            Text("Callout 14").lumoStyle(.callout)
            Text("Caption 12").lumoStyle(.caption)
            Text("Micro 11 label").lumoStyle(.micro).foregroundStyle(LumoColor.textTertiary)
        }
        .foregroundStyle(LumoColor.textPrimary)
        .padding(.horizontal, LumoSpacing.textMargin - LumoSpacing.cardMargin)
    }

    private var glass: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                glassSample("Glass", strong: false)
                glassSample("Strong", strong: true)
            }
            Text("Hero card · radius 34")
                .lumoStyle(.headline)
                .foregroundStyle(LumoColor.textPrimary)
                .frame(maxWidth: .infinity, minHeight: 120)
                .glassBackground(cornerRadius: LumoRadius.hero)
            RaisedGlassPill(glow: true).frame(height: 44)
        }
        .padding(16)
        .background(
            LumoColor.iridescent.opacity(0.3),
            in: RoundedRectangle(cornerRadius: LumoRadius.hero, style: .continuous)
        )
    }

    private func glassSample(_ title: String, strong: Bool) -> some View {
        Text(title)
            .lumoStyle(.callout)
            .foregroundStyle(LumoColor.textPrimary)
            .frame(maxWidth: .infinity, minHeight: 80)
            .glassBackground(cornerRadius: LumoRadius.card, strong: strong)
    }

    private var buttons: some View {
        VStack(spacing: 12) {
            PrimaryButton(title: "Generate", systemImage: "sparkles") {}
            PrimaryButton(title: "Primary disabled") {}.disabled(true)
            WhiteButton(title: "Continue") {}
            WhiteButton(title: "White disabled") {}.disabled(true)
            GlassButton(title: "Choose photo", systemImage: "photo") {}
            HStack(spacing: 10) {
                GlassButton(title: "Compact", fullWidth: false) {}
                GlassIconButton(systemImage: "xmark", accessibilityLabel: "Close") {}
                GlassIconButton(systemImage: "square.and.arrow.up", accessibilityLabel: "Share") {}
                GlassIconButton(systemImage: "heart", accessibilityLabel: "Like") {}
            }
        }
    }

    private var chips: some View {
        HStack(spacing: 8) {
            Chip(title: "Normal") {}
            Chip(title: "Selected", style: .selected) {}
            Chip(title: "Solid", systemImage: "checkmark", style: .solid) {}
        }
    }

    private var segmented: some View {
        VStack(spacing: 12) {
            GlassSegmented(options: [
                SegmentOption(value: "1:1", title: "1:1"),
                SegmentOption(value: "3:4", title: "3:4"),
                SegmentOption(value: "9:16", title: "9:16"),
            ], selection: $ratio)
            GlassSegmented(options: [
                SegmentOption(value: "std", title: "Standard", subtitle: "1 credit"),
                SegmentOption(value: "hd", title: "HD", subtitle: "2 credits"),
            ], selection: $quality)
        }
    }

    private var creditPill: some View {
        HStack(spacing: 12) {
            CreditPill(count: credits)
            GlassIconButton(systemImage: "plus", accessibilityLabel: "Add credit") {
                withAnimation { credits += 1 }
            }
        }
    }

    private var tabBars: some View {
        VStack(spacing: 14) {
            FloatingTabBar(selection: $tab)
            FloatingTabBar(selection: .constant(.filters), badges: [.creations: 3])
            FloatingTabBar(selection: .constant(.creations), badges: [.aiCreate: 1, .filters: 12])
        }
        .frame(maxWidth: .infinity)
    }

    private var photoCards: some View {
        HStack(spacing: 10) {
            PhotoCard(image: LumoSample.photo(0), title: "Golden hour")
            PhotoCard(image: LumoSample.photo(1), title: "Studio portrait")
        }
    }
}

#Preview { DesignSystemPreview() }
#endif

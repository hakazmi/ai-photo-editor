import SwiftUI

// MARK: - Credit pill

/// Glass capsule with an iridescent sparkle badge followed by the credit count.
struct CreditPill: View {
    let count: Int

    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(LumoColor.iridescent)
                .frame(width: LumoMetrics.creditIcon, height: LumoMetrics.creditIcon)
                .overlay {
                    Image(systemName: "sparkle")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(LumoColor.inkOnIridescent)
                }
            Text("\(count)")
                .lumoStyle(.callout)
                .monospacedDigit()
                .foregroundStyle(LumoColor.textPrimary)
                .contentTransition(.numericText())
        }
        .padding(.leading, 6)
        .padding(.trailing, 14)
        .frame(height: 36)
        .glassBackground(cornerRadius: LumoRadius.pill)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(count) credits")
    }
}

// MARK: - Photo card

/// Rounded image card with a glass title label at the bottom-left.
struct PhotoCard: View {
    let image: Image
    let title: String
    var aspectRatio: CGFloat = 3 / 4
    /// Fixed height; when set the card fills the available width instead of using `aspectRatio`.
    var height: CGFloat? = nil
    /// VoiceOver label; defaults to `title`.
    var accessibilityText: String? = nil

    var body: some View {
        sizedBase
            .overlay {
                image
                    .resizable()
                    .scaledToFill()
            }
            .clipShape(RoundedRectangle(cornerRadius: LumoRadius.card, style: .continuous))
            .overlay(alignment: .bottomLeading) { GlassTitleLabel(title: title) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityText ?? title)
            .accessibilityAddTraits(.isImage)
    }
}

extension PhotoCard {
    @ViewBuilder
    fileprivate var sizedBase: some View {
        if let height {
            Color.clear.frame(maxWidth: .infinity).frame(height: height)
        } else {
            Color.clear.aspectRatio(aspectRatio, contentMode: .fit)
        }
    }
}

/// Glass capsule title at the bottom-left of photo cards.
struct GlassTitleLabel: View {
    let title: String

    var body: some View {
        Text(title)
            .lumoStyle(.caption)
            .lineLimit(1)
            .foregroundStyle(LumoColor.textPrimary)
            .padding(.horizontal, 12)
            .frame(height: 30)
            .glassBackground(cornerRadius: LumoRadius.pill)
            .padding(10)
    }
}

// MARK: - Section header

/// Uppercase micro label at tertiary text colour.
extension View {
    /// Bottom-sheet chrome: fixed height, large corner radius, the dark sheet background with a hairline edge,
    /// and a drag indicator.
    func lumoSheet(height: CGFloat) -> some View {
        presentationDetents([.height(height)])
            .presentationCornerRadius(LumoRadius.sheet)
            .presentationBackground {
                LumoColor.sheetBackground
                    .overlay(alignment: .top) {
                        UnevenRoundedRectangle(topLeadingRadius: LumoRadius.sheet, topTrailingRadius: LumoRadius.sheet,
                                               style: .continuous)
                            .strokeBorder(LumoColor.glassStroke, lineWidth: 1)
                            .padding(.bottom, -2)
                    }
            }
            .presentationDragIndicator(.visible)
    }
}

/// Round tinted icon above a sheet title (e.g. red trash on Clear history).
struct SheetIcon: View {
    let systemImage: String
    var destructive = false

    var body: some View {
        Image(systemName: systemImage)
            .font(.system(size: 22, weight: .medium))
            .foregroundStyle(destructive ? LumoColor.destructiveText : LumoColor.textPrimary)
            .frame(width: 58, height: 58)
            .background(Circle().fill(destructive ? LumoColor.destructiveTint : LumoColor.glassFillStrong))
            .overlay(Circle().strokeBorder(destructive ? LumoColor.destructive.opacity(0.35) : LumoColor.glassStroke,
                                           lineWidth: 1))
            .accessibilityHidden(true)
    }
}

struct SectionHeader: View {
    let title: String

    init(_ title: String) {
        self.title = title
    }

    var body: some View {
        Text(title)
            .lumoStyle(.micro)
            .foregroundStyle(LumoColor.textTertiary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

// MARK: - Placeholder screen

/// Temporary feature screen: display title plus a glass "Coming in step N" card.
struct PlaceholderScreen<Accessory: View>: View {
    let title: String
    let step: Int
    @ViewBuilder var accessory: Accessory

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .center, spacing: 8) {
                    Text(title)
                        .lumoStyle(.display)
                        .foregroundStyle(LumoColor.textPrimary)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    accessory
                }
                .padding(.horizontal, LumoSpacing.textMargin - LumoSpacing.cardMargin)

                VStack(alignment: .leading, spacing: 8) {
                    SectionHeader("Step \(step)")
                    Text("Coming in step \(step)")
                        .lumoStyle(.headline)
                        .foregroundStyle(LumoColor.textPrimary)
                    Text("This screen is a placeholder while the design system and app shell come together.")
                        .lumoStyle(.body)
                        .foregroundStyle(LumoColor.textSecondary)
                }
                .padding(LumoSpacing.textMargin)
                .frame(maxWidth: .infinity, alignment: .leading)
                .glassBackground(cornerRadius: LumoRadius.card)
            }
            .padding(.horizontal, LumoSpacing.cardMargin)
            .padding(.top, 12)
            .padding(.bottom, 120)
        }
        .scrollIndicators(.hidden)
    }
}

extension PlaceholderScreen where Accessory == EmptyView {
    init(title: String, step: Int) {
        self.init(title: title, step: step) { EmptyView() }
    }
}

#if DEBUG
/// Generated gradient "photos" for previews and the design-system screen.
enum LumoSample {
    static func photo(_ index: Int) -> Image {
        Image(uiImage: PlaceholderArtwork.image(seed: index, variant: index.isMultiple(of: 2) ? .after : .before))
    }
}

#Preview("Components") {
    VStack(alignment: .leading, spacing: 20) {
        SectionHeader("Credits")
        CreditPill(count: 128)
        SectionHeader("Photo cards")
        HStack(spacing: 10) {
            PhotoCard(image: LumoSample.photo(0), title: "Golden hour")
            PhotoCard(image: LumoSample.photo(2), title: "Studio")
        }
    }
    .padding(LumoSpacing.cardMargin)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    .background(LumoColor.background)
}

#Preview("Placeholder screen") {
    PlaceholderScreen(title: "Filters", step: 3)
        .background(LumoColor.background)
}
#endif

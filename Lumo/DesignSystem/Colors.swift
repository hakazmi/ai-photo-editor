import SwiftUI

// MARK: - Colour tokens

/// Every colour used in the app. Feature views must use these tokens and never hard-code hex values.
enum LumoColor {
    static let background = Color(hex: 0x050506)

    static let textPrimary = Color(hex: 0xFAFAFA)
    static let textSecondary = textPrimary.opacity(0.70)
    static let textTertiary = textPrimary.opacity(0.55)

    static let glassFill = Color.white.opacity(0.07)
    static let glassFillStrong = Color.white.opacity(0.12)
    static let glassStroke = Color.white.opacity(0.14)
    static let glassHighlight = Color.white.opacity(0.22)

    static let iridescentCyan = Color(hex: 0xA7F0FF)
    static let iridescentLilac = Color(hex: 0xCDB8FF)
    static let iridescentPink = Color(hex: 0xFFC9E3)
    static let iridescentStops: [Color] = [iridescentCyan, iridescentLilac, iridescentPink]

    /// Soft glow colour used under iridescent elements (apply at ~25% opacity).
    static let iridescentGlow = iridescentLilac

    static let inkOnIridescent = Color(hex: 0x0A0A0C)

    static let destructive = Color(hex: 0xE5484D)
    static let destructiveText = Color(hex: 0xFF9A9A)
    static let success = Color(hex: 0x9BE7C4)

    /// Background of bottom sheets (confirmations, offers).
    static let sheetBackground = Color(hex: 0x17171B)
    /// Extra dimming of a screen behind a bottom sheet.
    static let sheetDim = Color.black.opacity(0.55)

    /// Flat fill of grouped list cards (rows share one surface, separated by hairlines).
    static let groupedFill = Color.white.opacity(0.06)

    /// Hairline separators (white 8%), e.g. the pinned bar's bottom border.
    static let hairline = Color.white.opacity(0.08)
    /// Background of the pinned glass bar (sits on top of a blur).
    static let barBackground = background.opacity(0.72)
    /// 1pt border of the sweep handle.
    static let handleBorder = Color.white.opacity(0.5)
    /// Bottom scrim over photos for text legibility.
    static let imageScrim = Color.black.opacity(0.45)
    /// Bottom plate under a filter name inside its thumbnail (gradient end).
    static let thumbPlate = Color.black.opacity(0.7)
    /// Darkening under the BEFORE/AFTER tags (on top of a blur) so they stay readable on bright photos.
    static let tagScrim = Color.black.opacity(0.4)
    /// Dark overlay on the blurred photo while generating.
    static let photoDim = Color.black.opacity(0.38)
    /// Backdrop behind a photo that doesn't fill its frame (editor canvas).
    static let canvas = Color.white.opacity(0.035)
    /// Moving highlight of loading placeholders.
    static let shimmerHighlight = Color.white.opacity(0.10)
    /// Soft red tint for error glass (failure icon circle).
    static let destructiveTint = destructive.opacity(0.22)
    /// Lavender scan line and glow on the Generating screen.
    static let scanLavender = iridescentLilac

    /// Shadow colour for floating elements.
    static let shadow = Color.black.opacity(0.55)

    /// Iridescent gradient at ~110° (leading-top → trailing-bottom).
    static let iridescent = LinearGradient(
        colors: iridescentStops,
        startPoint: UnitPoint(x: 0.03, y: 0.33),
        endPoint: UnitPoint(x: 0.97, y: 0.67)
    )
}

// MARK: - Radii, spacing, metrics

enum LumoRadius {
    static let hero: CGFloat = 34
    /// Look Detail before/after card.
    static let detail: CGFloat = 36
    /// Confirm Photo preview.
    static let photo: CGFloat = 30
    static let card: CGFloat = 26
    /// Paywall plan rows, pack rows.
    static let plan: CGFloat = 22
    /// Small photo thumbnails (Filter Lab strip).
    static let thumbnail: CGFloat = 14
    /// Editor filter-strip thumbnails (64×84).
    static let filterThumb: CGFloat = 14
    /// The photo in the editor.
    static let editorPhoto: CGFloat = 20
    static let sheet: CGFloat = 38
    /// Full capsule. `glassBackground(cornerRadius:)` maps this to `Capsule()`.
    static let pill: CGFloat = .infinity
}

enum LumoSpacing {
    /// Side margin for cards.
    static let cardMargin: CGFloat = 12
    /// Side margins of the photo in the editor (edge to edge minus this).
    static let photoMargin: CGFloat = 8
    /// Side margin for text.
    static let textMargin: CGFloat = 20
}

enum LumoMetrics {
    static let buttonHeight: CGFloat = 56
    static let chipHeight: CGFloat = 38
    static let tabBarHeight: CGFloat = 64
    static let minTapTarget: CGFloat = 44
    static let creditIcon: CGFloat = 22
    /// Round camera button on Look Detail.
    static let cameraButton: CGFloat = 56
}

// MARK: - Shadows

extension View {
    /// Shadow for floating elements: 0 16 40 black 55%.
    func floatingShadow() -> some View {
        shadow(color: LumoColor.shadow, radius: 20, x: 0, y: 16)
    }

    /// Soft iridescent glow, used under primary buttons and selected pills.
    func iridescentGlow(_ opacity: Double = 0.25, radius: CGFloat = 16, y: CGFloat = 6) -> some View {
        shadow(color: LumoColor.iridescentGlow.opacity(opacity), radius: radius, x: 0, y: y)
    }
}

// MARK: - Hex helper (DesignSystem only)

private extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: opacity
        )
    }
}

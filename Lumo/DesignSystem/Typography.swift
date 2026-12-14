import SwiftUI
import UIKit

// MARK: - Font weights

enum LumoFontWeight: Sendable {
    case regular, medium, semibold, bold

    static let all: [LumoFontWeight] = [.regular, .medium, .semibold, .bold]

    /// PostScript names of the bundled Geist files.
    var postScriptName: String {
        switch self {
        case .regular: "Geist-Regular"
        case .medium: "Geist-Medium"
        case .semibold: "Geist-SemiBold"
        case .bold: "Geist-Bold"
        }
    }

    var systemWeight: Font.Weight {
        switch self {
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        case .bold: .bold
        }
    }
}

enum LumoFont {
    /// Geist at the given size and weight; falls back to the system font if Geist is not bundled.
    static func geist(_ size: CGFloat, weight: LumoFontWeight) -> Font {
        if isInstalled(weight) {
            return .custom(weight.postScriptName, size: size)
        }
        return .system(size: size, weight: weight.systemWeight)
    }

    static func isInstalled(_ weight: LumoFontWeight) -> Bool {
        installed.contains(weight.postScriptName)
    }

    /// True when every Geist weight the app uses is registered.
    static var isGeistAvailable: Bool {
        LumoFontWeight.all.allSatisfy(isInstalled)
    }

    private static let installed: Set<String> = Set(
        LumoFontWeight.all
            .map(\.postScriptName)
            .filter { UIFont(name: $0, size: 12) != nil }
    )
}

// MARK: - Text styles

struct LumoTextStyle: Sendable {
    let size: CGFloat
    let weight: LumoFontWeight
    var tracking: CGFloat = 0
    var uppercase: Bool = false

    var font: Font { LumoFont.geist(size, weight: weight) }

    static let display = LumoTextStyle(size: 32, weight: .semibold, tracking: -1.2)
    static let title = LumoTextStyle(size: 24, weight: .semibold, tracking: -0.8)
    /// Section titles inside a screen ("Recent creations", "Settings") and sheet card titles.
    static let sectionTitle = LumoTextStyle(size: 20, weight: .semibold, tracking: -0.5)
    static let headline = LumoTextStyle(size: 17, weight: .semibold, tracking: -0.4)
    /// Prices on plan / pack rows.
    static let price = LumoTextStyle(size: 18, weight: .semibold, tracking: -0.3)
    static let body = LumoTextStyle(size: 15, weight: .regular)
    /// Paywall benefits, settings rows, onboarding body.
    static let bodyLarge = LumoTextStyle(size: 16, weight: .regular)
    static let callout = LumoTextStyle(size: 14, weight: .medium)
    /// Secondary lines in rows and cards (Creations, Profile).
    static let subhead = LumoTextStyle(size: 14, weight: .regular)
    static let caption = LumoTextStyle(size: 12, weight: .medium)
    /// Selected item labels (filter strip).
    static let captionStrong = LumoTextStyle(size: 12, weight: .semibold)
    static let micro = LumoTextStyle(size: 13, weight: .semibold, tracking: 1.4, uppercase: true)

    // Component-specific styles
    static let wordmark = LumoTextStyle(size: 24, weight: .bold, tracking: -1)
    static let button = LumoTextStyle(size: 16, weight: .semibold)
    static let segmentSubtitle = LumoTextStyle(size: 10, weight: .medium)
    static let badge = LumoTextStyle(size: 10, weight: .semibold)
    /// Compact BEFORE/AFTER tag on grid cards.
    static let tagCompact = LumoTextStyle(size: 10, weight: .semibold, tracking: 1, uppercase: true)
}

extension View {
    /// Applies a Lumo text style (font, tracking, case).
    func lumoStyle(_ style: LumoTextStyle) -> some View {
        font(style.font)
            .tracking(style.tracking)
            .textCase(style.uppercase ? .uppercase : nil)
    }
}

#if DEBUG
#Preview("Typography") {
    VStack(alignment: .leading, spacing: 12) {
        Text("Display").lumoStyle(.display)
        Text("Title").lumoStyle(.title)
        Text("Headline").lumoStyle(.headline)
        Text("Body text for longer copy.").lumoStyle(.body)
        Text("Callout").lumoStyle(.callout)
        Text("Caption").lumoStyle(.caption)
        Text("Micro label").lumoStyle(.micro).foregroundStyle(LumoColor.textTertiary)
    }
    .foregroundStyle(LumoColor.textPrimary)
    .padding(LumoSpacing.textMargin)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .background(LumoColor.background)
}
#endif

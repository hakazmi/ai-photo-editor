import Foundation

/// Manual adjustments of the Adjust tool. `allCases` is the tool-row order (left to right); the rendering order
/// is `AdjustPipeline.renderOrder`. Values are Int: bipolar tools −100…+100 (0 = centre), the others 0…100.
/// 0 is always an exact no-op.
enum AdjustTool: String, CaseIterable, Codable, Hashable, Sendable, CodingKeyRepresentable {
    case grain, bloom, exposure, brightness, contrast, highlights, shadows, brilliance, blackPoint
    case saturation, vibrance, warmth, tint, sharpen, vignette

    var title: String {
        switch self {
        case .grain: "Grain"
        case .bloom: "Bloom"
        case .exposure: "Exposure"
        case .brightness: "Brightness"
        case .contrast: "Contrast"
        case .highlights: "Highlights"
        case .shadows: "Shadows"
        case .brilliance: "Brilliance"
        case .blackPoint: "Black Point"
        case .saturation: "Saturation"
        case .vibrance: "Vibrance"
        case .warmth: "Warmth"
        case .tint: "Tint"
        case .sharpen: "Sharpen"
        case .vignette: "Vignette"
        }
    }

    var systemImage: String {
        switch self {
        case .grain: "circle.dotted"
        case .bloom: "sparkles"
        case .exposure: "plusminus.circle"
        case .brightness: "sun.max"
        case .contrast: "circle.lefthalf.filled"
        case .highlights: "sun.max.circle"
        case .shadows: "moon"
        case .brilliance: "wand.and.rays"
        case .blackPoint: "circle.fill"
        case .saturation: "drop.halffull"
        case .vibrance: "paintpalette"
        case .warmth: "thermometer.medium"
        case .tint: "eyedropper.halffull"
        case .sharpen: "triangle"
        case .vignette: "circle.dashed.inset.filled"
        }
    }

    /// −100…+100 with 0 in the centre; otherwise 0…100.
    var isBipolar: Bool {
        switch self {
        case .grain, .bloom, .sharpen, .vignette: false
        default: true
        }
    }

    var range: ClosedRange<Int> { isBipolar ? -100...100 : 0...100 }

    /// "+24", "−15" (minus sign), "0".
    static func label(_ value: Int) -> String {
        value > 0 ? "+\(value)" : value < 0 ? "\u{2212}\(-value)" : "0"
    }

    /// `-adjust exposure=40,contrast=-20` (DEBUG launch argument). Unknown names and out-of-range values are dropped/clamped.
    static func parse(_ text: String) -> [AdjustTool: Int] {
        var result: [AdjustTool: Int] = [:]
        for pair in text.split(separator: ",") {
            let parts = pair.split(separator: "=").map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, let tool = named(parts[0]), let value = Int(parts[1]) else { continue }
            let clamped = min(max(value, tool.range.lowerBound), tool.range.upperBound)
            if clamped != 0 { result[tool] = clamped }
        }
        return result
    }

    /// Case-insensitive name or title ("blackpoint", "black-point", "Black Point").
    static func named(_ text: String) -> AdjustTool? {
        let key = text.lowercased().filter(\.isLetter)
        return allCases.first { $0.rawValue.lowercased() == key }
    }
}

import SwiftUI
import UIKit

/// Generated gradient artwork used whenever a real photo is missing, so the UI never shows empty boxes.
/// "Before" art is dark and muted; "after" art uses the iridescent palette.
enum PlaceholderArtwork {
    enum Variant: Sendable {
        case before, after
    }

    /// A cached 300×400 placeholder. Safe to call from any thread.
    static func image(seed: Int, variant: Variant) -> UIImage {
        let key = "\(variant)-\(abs(seed) % 3)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        let image = render(colors(seed: abs(seed) % 3, variant: variant))
        cache.setObject(image, forKey: key)
        return image
    }

    /// Stable seed for a string id (Swift's `hashValue` changes between launches).
    static func seed(for id: String) -> Int {
        id.unicodeScalars.reduce(0) { $0 &+ Int($1.value) }
    }

    private static let cache = NSCache<NSString, UIImage>()

    private static func colors(seed: Int, variant: Variant) -> [Color] {
        switch variant {
        case .before:
            let muted = [LumoColor.textTertiary, LumoColor.glassHighlight, LumoColor.glassStroke][seed]
            return [muted, LumoColor.inkOnIridescent]
        case .after:
            let stops = LumoColor.iridescentStops
            return [stops[seed % stops.count], stops[(seed + 1) % stops.count], LumoColor.background]
        }
    }

    private static func render(_ colors: [Color]) -> UIImage {
        let size = CGSize(width: 300, height: 400)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            let cgColors = colors.map { UIColor($0).cgColor } as CFArray
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: cgColors, locations: nil) {
                context.cgContext.drawLinearGradient(
                    gradient, start: .zero, end: CGPoint(x: size.width, y: size.height), options: []
                )
            }
            UIColor(LumoColor.glassHighlight).setFill()
            context.cgContext.fillEllipse(in: CGRect(x: 90, y: 110, width: 120, height: 120))
        }
    }
}

#if DEBUG
#Preview("Placeholder artwork") {
    HStack(spacing: 10) {
        ForEach(0..<3) { seed in
            VStack(spacing: 10) {
                PhotoCard(image: Image(uiImage: PlaceholderArtwork.image(seed: seed, variant: .before)), title: "Before")
                PhotoCard(image: Image(uiImage: PlaceholderArtwork.image(seed: seed, variant: .after)), title: "After")
            }
        }
    }
    .padding(LumoSpacing.cardMargin)
    .background(LumoColor.background)
}
#endif

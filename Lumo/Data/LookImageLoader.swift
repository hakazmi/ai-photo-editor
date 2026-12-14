import ImageIO
import SwiftUI
import UIKit

/// Loads `SampleLooks/<name>.jpg` downsampled to display size with ImageIO, cached in memory.
/// Missing files fall back to `PlaceholderArtwork` (different tint for before vs after).
final class LookImageLoader: @unchecked Sendable {
    static let shared = LookImageLoader()

    private let cache = NSCache<NSString, UIImage>()
    private let bundle: Bundle

    init(bundle: Bundle = .main) {
        self.bundle = bundle
        cache.countLimit = 120
    }

    /// Cached image for this size, if already decoded.
    func cachedImage(for look: Look, gender: LookGender, side: LookImageSide, pixelSize: CGSize) -> UIImage? {
        cache.object(forKey: key(Self.imageName(look, gender, side), pixelSize))
    }

    /// Decodes off the main thread; never returns an empty result.
    func image(for look: Look, gender: LookGender, side: LookImageSide, pixelSize: CGSize) async -> UIImage {
        let name = Self.imageName(look, gender, side)
        let cacheKey = key(name, pixelSize)
        if let cached = cache.object(forKey: cacheKey) { return cached }

        let url = name.isEmpty ? nil : bundle.url(forResource: name, withExtension: "jpg")
        let decoded = await Task.detached(priority: .userInitiated) {
            url.flatMap { Self.downsample($0, toFill: pixelSize) }
        }.value

        let image = decoded ?? Self.placeholder(for: look, side: side)
        cache.setObject(image, forKey: cacheKey)
        return image
    }

    /// Bundled file name for the gender's sample pair ("" when the look has no samples → placeholder).
    static func imageName(_ look: Look, _ gender: LookGender, _ side: LookImageSide) -> String {
        look.samples(for: gender)?.name(side) ?? ""
    }

    static func placeholder(for look: Look, side: LookImageSide) -> UIImage {
        PlaceholderArtwork.image(seed: PlaceholderArtwork.seed(for: look.id), variant: side == .before ? .before : .after)
    }

    private func key(_ name: String, _ size: CGSize) -> NSString {
        "\(name)@\(Int(size.width))x\(Int(size.height))" as NSString
    }

    /// Thumbnail just big enough to aspect-fill `target` (in pixels).
    private static func downsample(_ url: URL, toFill target: CGSize) -> UIImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? CGFloat,
              let height = properties[kCGImagePropertyPixelHeight] as? CGFloat,
              width > 0, height > 0
        else { return nil }

        let fillScale = max(target.width / width, target.height / height)
        let maxPixel = min(max(width, height), ceil(max(width, height) * fillScale))
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ] as CFDictionary
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}

/// Loads a look's photo for a display size and hands the resulting `Image` to `content`.
/// Shows the cached image immediately when available, otherwise the placeholder until decoded.
struct LookImageReader<Content: View>: View {
    let look: Look
    let gender: LookGender
    let side: LookImageSide
    /// Display size in points.
    let size: CGSize
    @ViewBuilder var content: (Image) -> Content

    @Environment(\.displayScale) private var displayScale
    @State private var loaded: UIImage?

    var body: some View {
        let pixelSize = CGSize(width: size.width * displayScale, height: size.height * displayScale)
        let image = loaded
            ?? LookImageLoader.shared.cachedImage(for: look, gender: gender, side: side, pixelSize: pixelSize)
            ?? LookImageLoader.placeholder(for: look, side: side)
        content(Image(uiImage: image))
            .task(id: "\(look.id)-\(gender)-\(side)-\(Int(pixelSize.width))x\(Int(pixelSize.height))") {
                loaded = await LookImageLoader.shared.image(for: look, gender: gender, side: side, pixelSize: pixelSize)
            }
    }
}

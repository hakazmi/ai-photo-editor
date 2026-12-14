import CoreGraphics
import CoreImage
import Foundation
import ImageIO

/// The user's photo as the filter engine sees it: the encoded original (never decoded at full size
/// unless exporting) plus cached, upright, downscaled copies for preview and thumbnails.
final class FilterPhoto: @unchecked Sendable, Identifiable, Hashable {
    let id = UUID()
    /// Pixel size of the original after orientation.
    let pixelSize: CGSize
    /// True when the original is tagged Display P3 (exports keep P3).
    let isDisplayP3: Bool
    /// EXIF orientation of the encoded original.
    let orientation: CGImagePropertyOrientation
    private let source: CGImageSource
    private let lock = NSLock()
    private var downsampled: [Int: CGImage] = [:]

    convenience init?(url: URL) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        self.init(source: source)
    }

    convenience init?(data: Data) {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        self.init(source: source)
    }

    private init?(source: CGImageSource) {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? CGFloat,
              let height = properties[kCGImagePropertyPixelHeight] as? CGFloat
        else { return nil }
        let orientation = (properties[kCGImagePropertyOrientation] as? UInt32) ?? 1
        self.source = source
        self.orientation = CGImagePropertyOrientation(rawValue: orientation) ?? .up
        pixelSize = (5...8).contains(orientation) ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
        let profile = (properties[kCGImagePropertyProfileName] as? String) ?? ""
        isDisplayP3 = profile.localizedCaseInsensitiveContains("P3")
    }

    var longSide: CGFloat { max(pixelSize.width, pixelSize.height) }

    static func == (lhs: FilterPhoto, rhs: FilterPhoto) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    /// Frees the downscaled copies (preview / thumbnail bases); the encoded source stays.
    func releaseCaches() {
        lock.withLock { downsampled.removeAll() }
    }

    /// Upright copy no larger than `maxSide` on its long side (cached per size).
    func image(maxSide: CGFloat) -> CGImage? {
        let side = Int(min(maxSide, longSide).rounded())
        if let cached = lock.withLock({ downsampled[side] }) { return cached }
        guard let image = decode(maxSide: CGFloat(side)) else { return nil }
        lock.withLock { downsampled[side] = image }
        return image
    }

    /// Decodes without caching (exports), applying orientation.
    func decode(maxSide: CGFloat) -> CGImage? {
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(maxSide.rounded(.down)),
        ] as CFDictionary
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options)
    }
}

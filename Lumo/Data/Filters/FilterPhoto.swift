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
    private var detectedFaces: [FaceLandmarks] = []
    private var retouchCache: [RetouchFace?]?
    private var retouchMs: Double = 0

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

    /// Faces found by `FaceDetector` (normalised, upright, largest first); empty until detection ran. Every render
    /// of this photo (preview, sharp zoom, save) warps with these.
    var faces: [FaceLandmarks] {
        get { lock.withLock { detectedFaces } }
        set { lock.withLock { detectedFaces = newValue; retouchCache = nil } }
    }

    /// Retouch masks + skin colour per face, built once (on first use, or `prepareRetouch()` after detection) and
    /// kept until the faces change.
    func retouchFaces() -> [RetouchFace?] {
        if let cached = lock.withLock({ retouchCache }) { return cached }
        let faces = self.faces
        let start = ContinuousClock.now
        let built = RetouchMask.build(faces: faces, photoSize: pixelSize, sample: decode(maxSide: BeautifyTuning.skinSampleSide))
        let ms = start.duration(to: .now).milliseconds
        lock.withLock {
            if detectedFaces == faces {
                retouchCache = built
                retouchMs = ms
            }
        }
        return built
    }

    /// How long the last mask build took (ms).
    var retouchBuildMilliseconds: Double { lock.withLock { retouchMs } }

    /// What Beautify renders with: the faces, and Retouch's masks only when a Retouch slider is on (built then).
    func beautifyFaces(for state: BeautifyState) -> BeautifyFaces {
        BeautifyFaces(faces: faces, retouch: state.faces.values.contains { $0.hasRetouch } ? retouchFaces() : [])
    }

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

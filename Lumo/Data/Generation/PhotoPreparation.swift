import ImageIO
import UIKit
import UniformTypeIdentifiers

/// The user's photo, ready to upload: JPEG bytes (no EXIF/GPS) plus a small preview.
struct PreparedPhoto: Sendable {
    let data: Data
    let preview: UIImage
}

/// Image helpers for the generate flow (all safe to call off the main thread).
enum PhotoPreparation {
    static let maxUploadSide: CGFloat = 2048
    static let jpegQuality: CGFloat = 0.92
    /// Long side of the in-memory copy kept for display (thumbnails, compare).
    static let previewSide: CGFloat = 1080

    /// Decodes picked/captured image data, already rotated upright and downscaled (ImageIO thumbnail).
    static func loadImage(data: Data, maxPixel: CGFloat = 2048) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        return thumbnail(source, maxPixel: maxPixel)
    }

    static func loadImage(url: URL, maxPixel: CGFloat = 2048) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        return thumbnail(source, maxPixel: maxPixel)
    }

    /// Normalises orientation, resizes so the long side is ≤ 2048px, encodes JPEG q0.92 without metadata (the server
    /// passes it on without re-encoding).
    static func prepare(_ image: UIImage) -> PreparedPhoto? {
        let upright = redraw(image, maxSide: maxUploadSide)
        guard let cgImage = upright.cgImage, let data = encodeJPEG(cgImage, quality: jpegQuality) else { return nil }
        return PreparedPhoto(data: data, preview: redraw(upright, maxSide: previewSide))
    }

    /// Draws the image upright at scale 1, no larger than `maxSide` pixels on its long side.
    static func redraw(_ image: UIImage, maxSide: CGFloat) -> UIImage {
        let pixelSize = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        let factor = min(1, maxSide / max(pixelSize.width, pixelSize.height, 1))
        let target = CGSize(width: (pixelSize.width * factor).rounded(), height: (pixelSize.height * factor).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))   // applies imageOrientation
        }
    }

    /// JPEG with only the compression option set: no EXIF, GPS, TIFF or maker notes are written.
    static func encodeJPEG(_ image: CGImage, quality: CGFloat) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        let options = [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        CGImageDestinationAddImage(destination, image, options)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    private static func thumbnail(_ source: CGImageSource, maxPixel: CGFloat) -> UIImage? {
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ] as CFDictionary
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options).map { UIImage(cgImage: $0) }
    }
}

extension PhotoPreparation {
    /// A look's bundled sample at full size (used as the user's photo with `-mockPhoto`).
    static func sampleImage(lookId: String, gender: LookGender, side: LookImageSide) -> UIImage? {
        guard let look = CatalogStore.shared.look(id: lookId) else { return nil }
        let name = LookImageLoader.imageName(look, gender, side)
        guard !name.isEmpty, let url = Bundle.main.url(forResource: name, withExtension: "jpg") else {
            return LookImageLoader.placeholder(for: look, side: side)
        }
        return loadImage(url: url)
    }
}

import CoreGraphics
import CoreImage
import Foundation

/// Cheek skin colour (Core Image linear RGB): chromaticity r = R/(R+G+B), g = G/(R+G+B) and log luminance.
struct SkinModel: Sendable, Equatable {
    var meanR: Float, meanG: Float, sigmaR: Float, sigmaG: Float, meanLogY: Float, sigmaLogY: Float
}

/// What Retouch needs for one face, built ONCE per photo (`FilterPhoto.retouchFaces()`), reused by preview, sharp
/// zoom and save at any size: the face region (normalised, origin bottom left), a feathered RGBA mask covering it
/// (r = skin without eyes / brows / lips / nostrils, g = eye-bag crescents, b = open eyes' interiors) and the cheeks'
/// skin colour.
struct RetouchFace: @unchecked Sendable {   // CGImage is immutable and thread-safe
    let region: CGRect
    let mask: CGImage
    let skin: SkinModel
    /// Eye opening (height / width) per eye; Eye Bright skips an eye below `closedEyeRatio`.
    let eyeOpening: [CGFloat]
    /// The larger eye's width and (at least `minEyeHeightToWidth` × width) height, as fractions of the face width.
    let eyeWidthToFace: CGFloat
    let eyeHeightToFace: CGFloat
}

enum RetouchMask {
    /// Builds every face's mask from `sample` (an upright decode of the photo, any size) — call off the main thread.
    static func build(faces: [FaceLandmarks], photoSize: CGSize, sample: CGImage?) -> [RetouchFace?] {
        let pixels = sample.flatMap(SamplePixels.init)
        return faces.map { build($0, photoSize: photoSize, pixels: pixels) }
    }

    static func build(_ face: FaceLandmarks, photoSize: CGSize, pixels: SamplePixels?) -> RetouchFace? {
        guard let frame = FaceFrame(face, size: photoSize), face.faceContour.count >= 5 else { return nil }
        let geometry = RetouchGeometry(face: face, frame: frame)
        let W = frame.width
        // Region: everything drawn, plus room for the feathering.
        let all = geometry.skin + geometry.bags.flatMap { $0 }
        guard let minX = all.map(\.x).min(), let maxX = all.map(\.x).max(), let minY = all.map(\.y).min(),
              let maxY = all.map(\.y).max() else { return nil }
        let pad = W * BeautifyTuning.skinOuterFeather * 3
        let px = CGRect(x: minX - pad, y: minY - pad, width: maxX - minX + 2 * pad, height: maxY - minY + 2 * pad)
            .intersection(CGRect(origin: .zero, size: photoSize))
        guard px.width > 4, px.height > 4 else { return nil }
        let scale = BeautifyTuning.maskSide / max(px.width, px.height)
        let size = CGSize(width: (px.width * scale).rounded(.up), height: (px.height * scale).rounded(.up))
        func m(_ p: CGPoint) -> CGPoint { CGPoint(x: (p.x - px.minX) * scale, y: (p.y - px.minY) * scale) }

        let outer = MaskCanvas(size: size) { ctx in ctx.fillPolygon( geometry.skin.map(m)) }
        let exclusions = MaskCanvas(size: size) { ctx in
            for eye in geometry.eyes {
                ctx.fillPolygon( eye.points.map(m))
                ctx.strokePolygon( eye.points.map(m), width: 2 * BeautifyTuning.eyeExclusionMargin * eye.height * scale)
            }
            for brow in geometry.brows { ctx.strokeLine( brow.map(m), width: geometry.browWidth * scale) }
            ctx.fillPolygon( geometry.lips.map(m))
            ctx.strokePolygon( geometry.lips.map(m), width: geometry.lipMargin * 2 * scale)
            ctx.strokeLine( geometry.nostrils.map(m), width: geometry.nostrilWidth * scale)
        }
        let bags = MaskCanvas(size: size) { ctx in geometry.bags.forEach { ctx.fillPolygon( $0.map(m)) } }
        let openEyes = MaskCanvas(size: size) { ctx in
            for eye in geometry.eyes where eye.opening >= BeautifyTuning.closedEyeRatio { ctx.fillPolygon( eye.points.map(m)) }
        }
        let eyeH = geometry.eyes.map(\.height).max() ?? W * 0.05
        let eyeW = geometry.eyes.map(\.width).max() ?? W * 0.2
        guard let mask = MaskCanvas.combine(
            skin: outer.blurred(W * BeautifyTuning.skinOuterFeather * scale),
            minus: exclusions.blurred(W * BeautifyTuning.skinExclusionFeather * scale),
            bags: bags.blurred(eyeH * BeautifyTuning.eyeBagFeather * scale),
            eyes: openEyes.blurred(eyeW * BeautifyTuning.eyeBrightFeatherToEyeWidth * scale), size: size)
        else { return nil }
        let skin = pixels.flatMap { skinModel(geometry.cheeks, radius: 0.07 * W, photoSize: photoSize, pixels: $0) }
            ?? SkinModel(meanR: 0.45, meanG: 0.32, sigmaR: 0.03, sigmaG: 0.02, meanLogY: -1.6, sigmaLogY: 0.4)
        let region = CGRect(x: px.minX / photoSize.width, y: px.minY / photoSize.height,
                            width: px.width / photoSize.width, height: px.height / photoSize.height)
        return RetouchFace(region: region, mask: mask, skin: skin, eyeOpening: geometry.eyes.map(\.opening),
                           eyeWidthToFace: eyeW / W, eyeHeightToFace: max(eyeH, BeautifyTuning.minEyeHeightToWidth * eyeW) / W)
    }

    /// Mean and σ of the cheek disks' colours (the brightest / darkest 10% dropped: specular spots, pores, stray hair).
    static func skinModel(_ cheeks: [CGPoint], radius: CGFloat, photoSize: CGSize, pixels: SamplePixels) -> SkinModel? {
        var samples: [(r: Float, g: Float, l: Float)] = []
        let s = CGFloat(pixels.width) / photoSize.width
        let step = max(1, Int(radius * s / 8))
        for c in cheeks {
            let cx = Int(c.x * s), cy = pixels.height - 1 - Int(c.y * s), r = Int(radius * s)
            for y in stride(from: cy - r, through: cy + r, by: step) {
                for x in stride(from: cx - r, through: cx + r, by: step) where (x - cx) * (x - cx) + (y - cy) * (y - cy) <= r * r {
                    guard let rgb = pixels.linear(x: x, y: y) else { continue }
                    let sum = max(rgb.0 + rgb.1 + rgb.2, 1e-4)
                    let lum = max(0.2126 * rgb.0 + 0.7152 * rgb.1 + 0.0722 * rgb.2, 1e-4)
                    samples.append((rgb.0 / sum, rgb.1 / sum, log(lum)))
                }
            }
        }
        guard samples.count >= 20 else { return nil }
        samples.sort { $0.l < $1.l }
        let trim = samples.count / 10
        let kept = Array(samples[trim..<(samples.count - trim)])
        func stats(_ values: [Float]) -> (Float, Float) {
            let mean = values.reduce(0, +) / Float(values.count)
            let variance = values.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Float(values.count)
            return (mean, variance.squareRoot())
        }
        let (mr, sr) = stats(kept.map(\.r)), (mg, sg) = stats(kept.map(\.g)), (ml, sl) = stats(kept.map(\.l))
        return SkinModel(meanR: mr, meanG: mg, sigmaR: max(sr, BeautifyTuning.skinChromaSigmaFloor),
                         sigmaG: max(sg, BeautifyTuning.skinChromaSigmaFloor), meanLogY: ml,
                         sigmaLogY: max(sl, BeautifyTuning.skinLumaSigmaFloor))
    }
}

/// An upright sRGB decode's pixels (rows top first), read as Core Image linear RGB.
struct SamplePixels {
    let width: Int, height: Int
    private let bytes: [UInt8]

    init?(_ image: CGImage) {
        width = image.width
        height = image.height
        var buffer = [UInt8](repeating: 0, count: width * height * 4)
        guard let ctx = CGContext(data: &buffer, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        bytes = buffer
    }

    func linear(x: Int, y: Int) -> (Float, Float, Float)? {
        guard x >= 0, y >= 0, x < width, y < height else { return nil }
        let i = (y * width + x) * 4
        func lin(_ v: UInt8) -> Float {
            let c = Float(v) / 255
            return c <= 0.04045 ? c / 12.92 : powf((c + 0.055) / 1.055, 2.4)
        }
        return (lin(bytes[i]), lin(bytes[i + 1]), lin(bytes[i + 2]))
    }
}

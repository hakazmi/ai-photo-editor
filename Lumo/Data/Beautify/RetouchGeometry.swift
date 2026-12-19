import CoreGraphics
import CoreImage
import Foundation
import os

/// Retouch shapes for one face in photo pixels (origin bottom left), built in the face's own frame so they follow
/// its tilt: the skin outline (jaw contour + an estimated forehead arc), the areas kept out of the skin (eyes, brows,
/// lips, nostrils), the eye-bag crescents and the cheek sample points.
struct RetouchGeometry {
    struct Eye {
        let points: [CGPoint]
        let width: CGFloat
        let height: CGFloat
        var opening: CGFloat { width > 0 ? height / width : 0 }
    }

    let skin: [CGPoint]
    let eyes: [Eye]
    let brows: [[CGPoint]]
    let browWidth: CGFloat
    let lips: [CGPoint]
    let lipMargin: CGFloat
    let nostrils: [CGPoint]
    let nostrilWidth: CGFloat
    let bags: [[CGPoint]]
    let cheeks: [CGPoint]

    init(face: FaceLandmarks, frame: FaceFrame) {
        let px = { (n: CGPoint) in FaceLandmarks.pixel(n, in: frame.size) }
        // Skin: the jaw contour, closed over the forehead by a half ellipse above its two ends.
        let contour = face.faceContour.map(frame.local)
        let chinY = contour.map(\.y).min() ?? -frame.height / 2
        let first = contour.first ?? .zero, last = contour.last ?? .zero
        let baseY = (first.y + last.y) / 2, centreX = (first.x + last.x) / 2
        let top = BeautifyTuning.foreheadToEyeChin * -chinY
        let semiX = abs(last.x - first.x) / 2, semiY = max(top - baseY, 1)
        let fromRight = last.x > first.x
        let arc = (1..<24).map { i -> CGPoint in
            let theta = CGFloat(i) / 24 * .pi
            let a = fromRight ? theta : .pi - theta
            return CGPoint(x: centreX + semiX * cos(a), y: baseY + semiY * sin(a))
        }
        skin = (contour + arc).map(frame.world)

        eyes = [face.leftEye, face.rightEye].map { points in
            let local = points.map(frame.local)
            let w = (local.map(\.x).max() ?? 0) - (local.map(\.x).min() ?? 0)
            let h = (local.map(\.y).max() ?? 0) - (local.map(\.y).min() ?? 0)
            return Eye(points: points.map(px), width: w, height: h)
        }
        let eyeWidth = eyes.map(\.width).max() ?? frame.width * 0.2
        brows = [face.leftBrow, face.rightBrow].filter { !$0.isEmpty }.map { $0.map(px) }
        browWidth = BeautifyTuning.browStrokeToEyeWidth * eyeWidth
        lips = face.outerLips.map(px)
        let lipLocal = face.outerLips.map(frame.local)
        lipMargin = 0.25 * max((lipLocal.map(\.y).max() ?? 0) - (lipLocal.map(\.y).min() ?? 0), frame.width * 0.03)
        let noseLocal = face.nose.map(frame.local)
        // Nostrils: only the lowest third of the nose outline (the wings and the base), left to right.
        let noseLow = noseLocal.map(\.y).min() ?? 0, noseHigh = noseLocal.map(\.y).max() ?? 0
        nostrils = noseLocal.filter { $0.y <= noseLow + 0.35 * (noseHigh - noseLow) }.sorted { $0.x < $1.x }.map(frame.world)
        let noseWidth = (noseLocal.map(\.x).max() ?? 0) - (noseLocal.map(\.x).min() ?? 0)
        nostrilWidth = BeautifyTuning.nostrilStrokeToNoseWidth * max(noseWidth, frame.width * 0.15)

        bags = [face.leftEye, face.rightEye].map { Self.crescent($0.map(frame.local), frame: frame) }
        // Cheeks: below each eye, level with the bottom of the nose (skin even on a bearded face).
        let noseBottom = noseLocal.map(\.y).min() ?? chinY * 0.45
        cheeks = [face.leftEye, face.rightEye].compactMap { points in
            FaceLandmarks.centroid(points.map(frame.local)).map { frame.world(CGPoint(x: $0.x * 1.05, y: noseBottom * 0.9)) }
        }
    }

    /// A crescent under the eye: the lower lid line moved down by `eyeBagGap`, `eyeBagDepth` × eye height deep in the
    /// middle, tapering to the corners.
    static func crescent(_ eye: [CGPoint], frame: FaceFrame) -> [CGPoint] {
        guard let minX = eye.map(\.x).min(), let maxX = eye.map(\.x).max(), maxX > minX,
              let centre = FaceLandmarks.centroid(eye) else { return [] }
        let w = maxX - minX
        let h = max((eye.map(\.y).max() ?? 0) - (eye.map(\.y).min() ?? 0), BeautifyTuning.minEyeHeightToWidth * w)
        // Lower lid: the corners and every point below the centre, left to right.
        let corners = [eye.min { $0.x < $1.x }!, eye.max { $0.x < $1.x }!]
        let lid = (corners + eye.filter { $0.y < centre.y }).sorted { $0.x < $1.x }
        func lidY(_ x: CGFloat) -> CGFloat {
            for (a, b) in zip(lid, lid.dropFirst()) where x >= a.x && x <= b.x && b.x > a.x {
                return a.y + (b.y - a.y) * (x - a.x) / (b.x - a.x)
            }
            return centre.y
        }
        let n = 16
        let xs = (0...n).map { minX + w * CGFloat($0) / CGFloat(n) }
        let upper = xs.map { CGPoint(x: $0, y: lidY($0) - BeautifyTuning.eyeBagGap * h) }
        let lower = xs.reversed().map { x -> CGPoint in
            let f = (2 * (x - (minX + maxX) / 2) / w)
            let depth = BeautifyTuning.eyeBagDepth * h * sqrt(max(0, 1 - f * f))
            return CGPoint(x: x, y: lidY(x) - BeautifyTuning.eyeBagGap * h - depth)
        }
        return (upper + lower).map(frame.world)
    }
}

/// An 8-bit grey drawing (white shapes on black) the mask builder blurs and packs.
struct MaskCanvas {
    let image: CGImage?

    init(size: CGSize, draw: (CGContext) -> Void) {
        let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                            bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        ctx?.setFillColor(gray: 1, alpha: 1)
        ctx?.setStrokeColor(gray: 1, alpha: 1)
        ctx?.setLineCap(.round)
        ctx?.setLineJoin(.round)
        if let ctx { draw(ctx) }
        image = ctx?.makeImage()
    }

    /// Feathered (Gaussian σ in mask pixels); values only, no colour management.
    func blurred(_ sigma: CGFloat) -> CIImage {
        guard let image else { return CIImage.empty() }
        let ci = CIImage(cgImage: image, options: [.colorSpace: NSNull()])
        return sigma > 0.3 ? ci.applyingGaussianBlur(sigma: sigma).cropped(to: ci.extent) : ci
    }

    private static let log = Logger(subsystem: "com.syarix.lumo", category: "Beautify")

    static func combine(skin: CIImage, minus: CIImage, bags: CIImage, eyes: CIImage, size: CGSize) -> CGImage? {
        guard let kernel = RetouchKernels.pack,
              let packed = kernel.apply(extent: CGRect(origin: .zero, size: size), arguments: [skin, minus, bags, eyes])
        else { log.error("Retouch: mask kernel missing"); return nil }
        let w = Int(size.width), h = Int(size.height)
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        RenderEngine.shared.context.render(packed, toBitmap: &bytes, rowBytes: w * 4, bounds: packed.extent,
                                           format: .RGBA8, colorSpace: nil)
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                       space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

extension CGContext {
    func fillPolygon(_ points: [CGPoint]) {
        guard points.count >= 3 else { return }
        addLines(between: points)
        closePath()
        fillPath()
    }

    func strokePolygon(_ points: [CGPoint], width: CGFloat) {
        guard points.count >= 2, width > 0 else { return }
        setLineWidth(width)
        addLines(between: points)
        closePath()
        strokePath()
    }

    func strokeLine(_ points: [CGPoint], width: CGFloat) {
        guard points.count >= 2, width > 0 else { return }
        setLineWidth(width)
        addLines(between: points)
        strokePath()
    }
}

/// Retouch's Core Image kernels (`Retouch.metal`, in the app's default.metallib).
enum RetouchKernels {
    private static let log = Logger(subsystem: "com.syarix.lumo", category: "Beautify")
    private static let library: Data? = Bundle.main.url(forResource: "default", withExtension: "metallib")
        .flatMap { try? Data(contentsOf: $0) }

    private static func load(_ name: String) -> CIColorKernel? {
        guard let library, let kernel = try? CIColorKernel(functionName: name, fromMetalLibraryData: library) else {
            log.error("Retouch: kernel \(name, privacy: .public) failed to load")
            return nil
        }
        return kernel
    }

    static let retouch = load("lumoRetouch")
    static let guidedA = load("lumoGuidedA")
    static let guidedB = load("lumoGuidedB")
    static let pack = load("lumoPackMask")
}

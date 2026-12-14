import CoreImage
@testable import Lumo

/// An image rendered to 8-bit sRGB for measurements (luma, chroma, ΔE, local variance, vignetting).
struct Pixels {
    let size: CGSize
    let width: Int
    let height: Int
    /// sRGB-encoded 0…1, RGB interleaved.
    let rgb: [Float]

    init(_ image: CIImage, _ engine: RenderEngine, size: CGSize? = nil) {
        let bounds = CGRect(origin: image.extent.origin, size: size ?? image.extent.size).integral
        width = Int(bounds.width)
        height = Int(bounds.height)
        self.size = bounds.size
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        engine.context.render(image, toBitmap: &bytes, rowBytes: width * 4, bounds: bounds, format: .RGBA8,
                              colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        var out = [Float](repeating: 0, count: width * height * 3)
        for i in 0..<(width * height) {
            out[i * 3] = Float(bytes[i * 4]) / 255
            out[i * 3 + 1] = Float(bytes[i * 4 + 1]) / 255
            out[i * 3 + 2] = Float(bytes[i * 4 + 2]) / 255
        }
        rgb = out
    }

    var count: Int { width * height }

    func luma(_ i: Int) -> Float { 0.2126 * rgb[i * 3] + 0.7152 * rgb[i * 3 + 1] + 0.0722 * rgb[i * 3 + 2] }

    var meanLuma: Double { Double((0..<count).reduce(Float(0)) { $0 + luma($1) }) / Double(count) }

    var lumaStdDev: Double {
        let mean = meanLuma
        let sum = (0..<count).reduce(0.0) { $0 + pow(Double(luma($1)) - mean, 2) }
        return (sum / Double(count)).squareRoot()
    }

    /// Mean luma over the pixels whose luma in `reference` satisfies `predicate` (same geometry).
    func meanLuma(where predicate: (Float) -> Bool, reference: Pixels) -> Double {
        var sum = 0.0, n = 0
        for i in 0..<count where predicate(reference.luma(i)) {
            sum += Double(luma(i))
            n += 1
        }
        return n == 0 ? 0 : sum / Double(n)
    }

    private func channelMean(_ c: Int) -> Double {
        Double(stride(from: c, to: rgb.count, by: 3).reduce(Float(0)) { $0 + rgb[$1] }) / Double(count)
    }

    var redOverBlue: Double { channelMean(0) / max(channelMean(2), 1e-6) }
    var magentaOverGreen: Double { (channelMean(0) + channelMean(2)) / 2 - channelMean(1) }

    var lab: [SIMD3<Double>] { (0..<count).map { Self.lab(rgb[$0 * 3], rgb[$0 * 3 + 1], rgb[$0 * 3 + 2]) } }

    var meanChroma: Double { lab.reduce(0.0) { $0 + hypot($1.y, $1.z) } / Double(count) }

    /// Mean CIE76 ΔE against `other` (same size).
    func meanDeltaE(_ other: Pixels) -> Double {
        let a = lab, b = other.lab
        let n = min(a.count, b.count)
        return (0..<n).reduce(0.0) { sum, i in
            let d = a[i] - b[i]
            return sum + (d * d).sum().squareRoot()
        } / Double(n)
    }

    /// Mean |luma − mean of the 4 neighbours| (local variance / detail / grain).
    var highPass: Double {
        var sum = 0.0
        for y in 1..<(height - 1) {
            for x in 1..<(width - 1) {
                let i = y * width + x
                let neighbours = (luma(i - 1) + luma(i + 1) + luma(i - width) + luma(i + width)) / 4
                sum += Double(abs(luma(i) - neighbours))
            }
        }
        return sum / Double((width - 2) * (height - 2))
    }

    private func meanLuma(in rect: CGRect) -> Double {
        var sum = 0.0, n = 0
        for y in Int(rect.minY)..<Int(rect.maxY) {
            for x in Int(rect.minX)..<Int(rect.maxX) {
                sum += Double(luma(y * width + x))
                n += 1
            }
        }
        return sum / Double(max(n, 1))
    }

    /// Mean luma of the four 10% corner boxes.
    var cornerLuma: Double {
        let w = CGFloat(width), h = CGFloat(height), bw = w * 0.1, bh = h * 0.1
        return [CGRect(x: 0, y: 0, width: bw, height: bh), CGRect(x: w - bw, y: 0, width: bw, height: bh),
                CGRect(x: 0, y: h - bh, width: bw, height: bh), CGRect(x: w - bw, y: h - bh, width: bw, height: bh)]
            .map(meanLuma(in:)).reduce(0, +) / 4
    }

    /// Mean luma of the central 20% box.
    var centreLuma: Double {
        meanLuma(in: CGRect(x: CGFloat(width) * 0.4, y: CGFloat(height) * 0.4, width: CGFloat(width) * 0.2, height: CGFloat(height) * 0.2))
    }

    static func lab(_ r: Float, _ g: Float, _ b: Float) -> SIMD3<Double> {
        func lin(_ c: Float) -> Double {
            let c = Double(c)
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        let (lr, lg, lb) = (lin(r), lin(g), lin(b))
        let x = (0.4124 * lr + 0.3576 * lg + 0.1805 * lb) / 0.95047
        let y = 0.2126 * lr + 0.7152 * lg + 0.0722 * lb
        let z = (0.0193 * lr + 0.1192 * lg + 0.9505 * lb) / 1.08883
        func f(_ t: Double) -> Double { t > 0.008856 ? cbrt(t) : 7.787 * t + 16 / 116 }
        let (fx, fy, fz) = (f(x), f(y), f(z))
        return SIMD3(116 * fy - 16, 500 * (fx - fy), 200 * (fy - fz))
    }
}

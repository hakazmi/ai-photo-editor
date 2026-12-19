import CoreImage
import UIKit
import XCTest
@testable import Lumo

/// Writes Beautify contact sheets to `screenshots/beautify-stage2/` (git-ignored) when run with
/// `TEST_RUNNER_LUMO_WRITE_SHEETS=1` (skipped otherwise). Per stand-in photo with saved Mac landmarks:
/// `<photo>-tools.png` (every tool at −100 | original | +100, face crop), `<photo>-presets.png`, and
/// `<photo>-face-shape.png` (wider crop with background + an amplified difference map, to spot background bending).
final class BeautifySheetTests: XCTestCase {
    private let context = RenderEngine.shared.context

    func testWriteBeautifySheets() throws {
        guard ProcessInfo.processInfo.environment["LUMO_WRITE_SHEETS"] == "1" else { throw XCTSkip("set TEST_RUNNER_LUMO_WRITE_SHEETS=1") }
        let out = BeautifyTests.repoRoot.appendingPathComponent("screenshots/beautify-stage2")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        for name in BeautifyBenchmarkTests.standIns {
            guard let faces = BeautifyStage2Tests.fixtureFaces(name), let face = faces.first else { continue }
            let url = BeautifyTests.repoRoot.appendingPathComponent("Lumo/Resources/SampleLooks/\(name).jpg")
            let photo = try XCTUnwrap(FilterPhoto(url: url)?.decode(maxSide: 4096))
            let input = CIImage(cgImage: photo)
            let size = input.extent.size
            let box = CGRect(x: face.bounds.minX * size.width, y: face.bounds.minY * size.height,
                             width: face.bounds.width * size.width, height: face.bounds.height * size.height)
            let tight = Self.square(around: box, scale: 1.5, in: input.extent)
            let wide = Self.square(around: box, scale: 2.4, in: input.extent)
            func render(_ values: [BeautifySlider: Int], crop: CGRect) -> CGImage? {
                var state = BeautifyState()
                values.forEach { state[face: 0][$0.key] = $0.value }
                return context.createCGImage(BeautifyPipeline.apply(state, faces: faces, to: input), from: crop)
            }
            let tools: [(String, [BeautifySlider])] = [("Eyes", [.leftEye, .rightEye]), ("Nose size", [.noseSize]),
                                                      ("Nose width", [.noseWidth]), ("Lips size", [.lipsSize]),
                                                      ("Lips plump", [.lipsPlump]), ("Face slim", [.faceWidth]),
                                                      ("V-shape", [.vShape]), ("Chin", [.chin]), ("Jawline", [.jawline])]
            let original = render([:], crop: tight)
            let rows = tools.map { label, sliders in
                (label, [render(Dictionary(uniqueKeysWithValues: sliders.map { ($0, -100) }), crop: tight), original,
                         render(Dictionary(uniqueKeysWithValues: sliders.map { ($0, 100) }), crop: tight)])
            }
            try Self.write(Self.sheet(title: "\(name) · −100 | original | +100", rows: rows), to: out.appendingPathComponent("\(name)-tools.png"))

            let presets = BeautifyPreset.allCases.map { preset -> CGImage? in
                render(preset.values, crop: tight)
            }
            try Self.write(Self.sheet(title: "\(name) · presets: " + BeautifyPreset.allCases.map(\.title).joined(separator: " | "),
                            rows: [("", presets)]), to: out.appendingPathComponent("\(name)-presets.png"))

            let shapeRows = [("Face slim", BeautifySlider.faceWidth), ("V-shape", .vShape), ("Chin", .chin), ("Jawline", .jawline)]
                .map { label, slider -> (String, [CGImage?]) in
                    let plus = render([slider: 100], crop: wide), minus = render([slider: -100], crop: wide)
                    let base = render([:], crop: wide)
                    return (label, [minus, base, plus, Self.difference(base, plus)])
                }
            var all: [BeautifySlider: Int] = [:]
            BeautifyPreset.slim.values.forEach { all[$0.key] = $0.value }
            let allMax = render([.faceWidth: 100, .vShape: 100, .jawline: 100, .chin: 100], crop: wide)
            let base = render([:], crop: wide)
            try Self.write(Self.sheet(title: "\(name) · face shape −100 | original | +100 | difference ×6",
                            rows: shapeRows + [("All +100", [nil, base, allMax, Self.difference(base, allMax)])]),
                      to: out.appendingPathComponent("\(name)-face-shape.png"))
        }
    }

    // MARK: Drawing

    static func square(around box: CGRect, scale: CGFloat, in extent: CGRect) -> CGRect {
        let side = min(max(box.width, box.height) * scale, extent.width, extent.height)
        var r = CGRect(x: box.midX - side / 2, y: box.midY - side / 2, width: side, height: side)
        r.origin.x = min(max(r.minX, extent.minX), extent.maxX - side)
        r.origin.y = min(max(r.minY, extent.minY), extent.maxY - side)
        return r.integral
    }

    /// |a − b| × 6 in grey (white = moved), to see where pixels changed.
    static func difference(_ a: CGImage?, _ b: CGImage?, gain: CGFloat = 6) -> CGImage? {
        guard let a, let b else { return nil }
        let diff = CIImage(cgImage: b).applyingFilter("CIDifferenceBlendMode", parameters: [kCIInputBackgroundImageKey: CIImage(cgImage: a)])
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0])
            .applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: gain, y: 0, z: 0, w: 0),
                                                          "inputGVector": CIVector(x: 0, y: gain, z: 0, w: 0),
                                                          "inputBVector": CIVector(x: 0, y: 0, z: gain, w: 0)])
        return RenderEngine.shared.context.createCGImage(diff, from: diff.extent)
    }

    static func sheet(title: String, rows: [(String, [CGImage?])], tile: CGFloat = 260) -> UIImage {
        let columns = rows.map(\.1.count).max() ?? 1
        let label: CGFloat = 96, gap: CGFloat = 6, header: CGFloat = 34
        let size = CGSize(width: label + CGFloat(columns) * (tile + gap) + gap,
                          height: header + CGFloat(rows.count) * (tile + gap) + gap)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor(white: 0.08, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 15, weight: .semibold), .foregroundColor: UIColor.white]
            (title as NSString).draw(at: CGPoint(x: gap + 4, y: 8), withAttributes: attrs)
            for (r, row) in rows.enumerated() {
                let y = header + CGFloat(r) * (tile + gap)
                (row.0 as NSString).draw(in: CGRect(x: gap + 4, y: y + tile / 2 - 10, width: label - 8, height: 40), withAttributes: attrs)
                for (c, image) in row.1.enumerated() {
                    guard let image else { continue }
                    UIImage(cgImage: image).draw(in: CGRect(x: label + CGFloat(c) * (tile + gap), y: y, width: tile, height: tile))
                }
            }
        }
    }

    static func write(_ image: UIImage, to url: URL) throws {
        try XCTUnwrap(image.pngData()).write(to: url)
    }
}

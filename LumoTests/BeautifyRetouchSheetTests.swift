import CoreImage
import UIKit
import XCTest
@testable import Lumo

/// Writes Retouch sheets to `screenshots/beautify-stage3/` (git-ignored) with `TEST_RUNNER_LUMO_WRITE_SHEETS=1`
/// (skipped otherwise), per photo with saved Mac landmarks (`beautify-test-photos/` when it has JSON next to each
/// photo, else the stand-ins): `<photo>-retouch.png` (Smooth 0/50/100, Eye Bags 0/100, Eye Bright 0/100, each with a
/// difference map ×8, and the mask), `<photo>-presets.png` (full Beautify), `<photo>-texture.png` (cheek and forehead
/// close-ups at Smooth 0 | 100) and `<photo>-beard.png` (chin / jaw close-up at Smooth 0 | 100 | difference ×8).
final class BeautifyRetouchSheetTests: XCTestCase {
    private let context = RenderEngine.shared.context

    func testWriteRetouchSheets() throws {
        guard ProcessInfo.processInfo.environment["LUMO_WRITE_SHEETS"] == "1" else { throw XCTSkip("set TEST_RUNNER_LUMO_WRITE_SHEETS=1") }
        let out = BeautifyTests.repoRoot.appendingPathComponent("screenshots/beautify-stage3")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        for name in BeautifyBenchmarkTests.standIns {
            guard let faces = BeautifyStage2Tests.fixtureFaces(name), let face = faces.first else { continue }
            let url = BeautifyTests.repoRoot.appendingPathComponent("Lumo/Resources/SampleLooks/\(name).jpg")
            let photo = try XCTUnwrap(FilterPhoto(url: url))
            photo.faces = faces
            let model = try XCTUnwrap(photo.retouchFaces().first ?? nil)
            let input = CIImage(cgImage: try XCTUnwrap(photo.decode(maxSide: 4096)))
            let size = input.extent.size
            let frame = try XCTUnwrap(FaceFrame(face, size: size))
            let box = CGRect(x: face.bounds.minX * size.width, y: face.bounds.minY * size.height,
                             width: face.bounds.width * size.width, height: face.bounds.height * size.height)
            let tight = BeautifySheetTests.square(around: box, scale: 1.4, in: input.extent)
            let all = BeautifyFaces(faces: faces, retouch: photo.retouchFaces())
            func render(_ values: [BeautifySlider: Int], crop: CGRect) -> CGImage? {
                var state = BeautifyState()
                values.forEach { state[face: 0][$0.key] = $0.value }
                return context.createCGImage(BeautifyPipeline.apply(state, faces: all, to: input), from: crop)
            }
            let base = render([:], crop: tight)
            let diff = { (a: CGImage?) in BeautifySheetTests.difference(base, a, gain: 8) }
            let s50 = render([.smooth: 50], crop: tight), s100 = render([.smooth: 100], crop: tight)
            let b100 = render([.eyeBags: 100], crop: tight), e100 = render([.eyeBright: 100], crop: tight)
            try BeautifySheetTests.write(BeautifySheetTests.sheet(
                title: "\(name) · Retouch (difference ×8; mask: red skin, green eye bags, blue eyes)",
                rows: [("Smooth", [base, s50, s100, diff(s100)]), ("Eye Bags", [base, b100, nil, diff(b100)]),
                       ("Eye Bright", [base, e100, nil, diff(e100)]), ("Mask", [overlay(model, on: input, crop: tight)])]),
                to: out.appendingPathComponent("\(name)-retouch.png"))
            try BeautifySheetTests.write(BeautifySheetTests.sheet(
                title: "\(name) · presets: " + BeautifyPreset.allCases.map(\.title).joined(separator: " | "),
                rows: [("", BeautifyPreset.allCases.map { render($0.values, crop: tight) })]),
                to: out.appendingPathComponent("\(name)-presets.png"))

            // Close-ups (pixels enlarged): a cheek and the forehead; the chin / jaw for beards.
            let W = frame.width
            func closeUp(_ local: CGPoint, side: CGFloat) -> CGRect {
                let c = frame.world(local)
                return CGRect(x: c.x - side / 2, y: c.y - side / 2, width: side, height: side).integral.intersection(input.extent)
            }
            let eye = try XCTUnwrap(FaceLandmarks.centroid(face.leftEye.map(frame.local)))
            let noseBottom = face.nose.map(frame.local).map(\.y).min() ?? -W * 0.3
            let cheek = closeUp(CGPoint(x: eye.x, y: noseBottom * 0.85), side: 0.28 * W)
            let forehead = closeUp(CGPoint(x: frame.midX, y: 0.35 * W), side: 0.28 * W)
            let chinY = face.faceContour.map(frame.local).map(\.y).min() ?? -W
            let beard = closeUp(CGPoint(x: frame.midX + 0.18 * W, y: chinY * 0.8), side: 0.4 * W)
            try BeautifySheetTests.write(BeautifySheetTests.sheet(
                title: "\(name) · skin texture close-ups: Smooth 0 | 50 | 100", rows: [
                    ("Cheek", [render([:], crop: cheek), render([.smooth: 50], crop: cheek), render([.smooth: 100], crop: cheek)]),
                    ("Forehead", [render([:], crop: forehead), render([.smooth: 50], crop: forehead), render([.smooth: 100], crop: forehead)]),
                ], tile: 340), to: out.appendingPathComponent("\(name)-texture.png"))
            let b0 = render([:], crop: beard), b1 = render([.smooth: 100], crop: beard)
            try BeautifySheetTests.write(BeautifySheetTests.sheet(
                title: "\(name) · chin / jaw (beard): Smooth 0 | 100 | difference ×8",
                rows: [("", [b0, b1, BeautifySheetTests.difference(b0, b1, gain: 8)])], tile: 340),
                to: out.appendingPathComponent("\(name)-beard.png"))
        }
    }

    /// The cached mask laid over the photo (r skin, g eye bags, b eyes).
    private func overlay(_ model: RetouchFace, on input: CIImage, crop: CGRect) -> CGImage? {
        let e = input.extent
        let region = CGRect(x: model.region.minX * e.width, y: model.region.minY * e.height,
                            width: model.region.width * e.width, height: model.region.height * e.height)
        let mask = CIImage(cgImage: model.mask, options: [.colorSpace: NSNull()])
            .transformed(by: CGAffineTransform(translationX: region.minX, y: region.minY)
                .scaledBy(x: region.width / CGFloat(model.mask.width), y: region.height / CGFloat(model.mask.height)))
            .applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0.6, y: 0.6, z: 0.6, w: 0)])
        return context.createCGImage(mask.composited(over: input.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0])),
                                     from: crop)
    }
}

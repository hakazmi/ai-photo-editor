import CoreImage
import XCTest
@testable import Lumo

/// Retouch (Smooth, Eye Bags, Eye Bright) on sample photos with their Mac-detected landmarks.
final class RetouchTests: XCTestCase {
    private let context = RenderEngine.shared.context

    private struct Fixture {
        let photo: FilterPhoto
        let faces: [FaceLandmarks]
        let model: RetouchFace
        let input: CIImage
        var size: CGSize { input.extent.size }
        var all: BeautifyFaces { BeautifyFaces(faces: faces, retouch: [model]) }
        var region: CGRect {
            CGRect(x: model.region.minX * size.width, y: model.region.minY * size.height,
                   width: model.region.width * size.width, height: model.region.height * size.height)
        }
    }

    private func fixture(_ name: String) throws -> Fixture {
        let faces = try XCTUnwrap(BeautifyStage2Tests.fixtureFaces(name))
        let photo = try XCTUnwrap(FilterPhoto(url: BeautifyTests.repoRoot.appendingPathComponent("Lumo/Resources/SampleLooks/\(name).jpg")))
        photo.faces = faces
        let model = try XCTUnwrap(photo.retouchFaces().first ?? nil)
        return Fixture(photo: photo, faces: faces, model: model, input: CIImage(cgImage: try XCTUnwrap(photo.decode(maxSide: 4096))))
    }

    private func render(_ f: Fixture, _ values: [BeautifySlider: Int], input: CIImage? = nil, all: BeautifyFaces? = nil) -> CIImage {
        var state = BeautifyState()
        values.forEach { state[face: 0][$0.key] = $0.value }
        return BeautifyPipeline.apply(state, faces: all ?? f.all, to: input ?? f.input)
    }

    // MARK: Tests

    func testStrengthZeroIsBitIdentical() throws {
        let f = try fixture("glam-shot_women_before")
        var state = BeautifyState()
        state[face: 0][.smooth] = 40
        state[face: 0][.smooth] = 0
        XCTAssertTrue(BeautifyPipeline.apply(state, faces: f.all, to: f.input) === f.input)
        XCTAssertTrue(RetouchPipeline.apply(BeautifyState(), faces: f.faces, retouch: [f.model], to: f.input) === f.input)
        XCTAssertEqual(BeautifySlider.smooth.range, 0...100, "Retouch sliders go one way")
        var face = BeautifyState.Face()
        face[.eyeBags] = -30
        XCTAssertEqual(face[.eyeBags], 0, "negative Retouch values clamp to 0")
    }

    func testSkinMaskKeepsOutEyesBrowsLipsAndNostrils() throws {
        for name in ["glam-shot_women_before", "dive-bar_men_before", "golden-hour_men_before"] {
            let f = try fixture(name)
            let mask = try MaskReader(f.model, size: f.size)
            let px = { (n: CGPoint) in FaceLandmarks.pixel(n, in: f.size) }
            for (label, points) in [("left eye", f.faces[0].leftEye), ("right eye", f.faces[0].rightEye),
                                    ("left brow", f.faces[0].leftBrow), ("right brow", f.faces[0].rightBrow)] {
                let centre = try XCTUnwrap(FaceLandmarks.centroid(points))
                XCTAssertLessThan(mask.skin(at: px(centre)), 0.1, "\(name): \(label) in the skin mask")
            }
            for p in f.faces[0].outerLips + [try XCTUnwrap(FaceLandmarks.centroid(f.faces[0].outerLips))] {
                XCTAssertLessThan(mask.skin(at: px(p)), 0.35, "\(name): lips in the skin mask")
            }
            let frame = try XCTUnwrap(FaceFrame(f.faces[0], size: f.size))
            let nose = f.faces[0].nose.map(frame.local)
            let lowest = try XCTUnwrap(nose.min { $0.y < $1.y })
            XCTAssertLessThan(mask.skin(at: frame.world(lowest)), 0.35, "\(name): nostrils in the skin mask")
            let geometry = RetouchGeometry(face: f.faces[0], frame: frame)
            for cheek in geometry.cheeks { XCTAssertGreaterThan(mask.skin(at: cheek), 0.9, "\(name): cheek not in the skin mask") }
            XCTAssertGreaterThan(mask.skin(at: frame.world(CGPoint(x: frame.midX, y: 0.3 * frame.width))), 0.9, "\(name): forehead")
        }
    }

    /// At Smooth 100 the skin keeps ≥ 30% of its fine texture (RMS of a Laplacian on cheek skin).
    func testSmoothKeepsTextureAt100() throws {
        for name in BeautifyBenchmarkTests.standIns {
            let f = try fixture(name)
            let frame = try XCTUnwrap(FaceFrame(f.faces[0], size: f.size))
            let cheeks = RetouchGeometry(face: f.faces[0], frame: frame).cheeks
            let mask = try MaskReader(f.model, size: f.size)
            let before = Luma(f.input, context), after = Luma(render(f, [.smooth: 100]), context)
            let r = 0.07 * frame.width
            let points = cheeks.flatMap { c in
                before.points(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)).filter {
                    hypot($0.x - c.x, $0.y - c.y) <= r && mask.skin(at: $0) > 0.95
                }
            }
            XCTAssertGreaterThan(points.count, 100, name)
            let ratio = after.laplacianRMS(points) / before.laplacianRMS(points)
            let change = points.map { abs(after.value($0) - before.value($0)) }.reduce(0, +) / Float(points.count)
            print("RETOUCH_TEXTURE \(name): fine texture kept at Smooth 100 = \(String(format: "%.0f%%", ratio * 100)), " +
                  "mean change \(String(format: "%.2f", change)) (8-bit)")
            XCTAssertGreaterThan(ratio, 0.3, "\(name): plastic skin")
            XCTAssertLessThan(ratio, 0.95, "\(name): Smooth did nothing")
        }
    }

    /// Beard hairs survive Smooth 100: fine detail in the beard (chin / jaw below the mouth) stays ≥ 85%.
    func testSmoothKeepsBeardHair() throws {
        for name in ["dive-bar_men_before", "k-pop-idol_men_before"] {
            let f = try fixture(name)
            let frame = try XCTUnwrap(FaceFrame(f.faces[0], size: f.size))
            let chinY = f.faces[0].faceContour.map(frame.local).map(\.y).min() ?? -frame.width
            let mouthY = FaceLandmarks.centroid(f.faces[0].outerLips).map { frame.local($0).y } ?? chinY / 2
            let before = Luma(f.input, context), after = Luma(render(f, [.smooth: 100]), context)
            let area = CGRect(x: frame.midX - 0.25 * frame.width, y: chinY, width: 0.5 * frame.width, height: (mouthY - chinY) * 0.7)
            let beard = grid(area).map(frame.world).filter { f.input.extent.insetBy(dx: 2, dy: 2).contains($0) }
            let ratio = after.laplacianRMS(beard) / before.laplacianRMS(beard)
            print("RETOUCH_BEARD \(name): beard detail kept at Smooth 100 = \(String(format: "%.0f%%", ratio * 100))")
            XCTAssertGreaterThan(ratio, 0.85, "\(name): beard smoothed")
        }
    }

    func testNothingChangesOutsideTheMask() throws {
        let f = try fixture("dive-bar_men_before")
        let mask = try MaskReader(f.model, size: f.size)
        let before = Luma(f.input, context), after = Luma(render(f, [.smooth: 100, .eyeBags: 100, .eyeBright: 100]), context)
        var outside = 0, changed = 0
        for p in before.points(in: f.input.extent) where mask.any(at: p) == 0 {
            outside += 1
            if before.rgb(p) != after.rgb(p) { changed += 1 }
        }
        XCTAssertGreaterThan(outside, 100_000)
        XCTAssertEqual(changed, 0, "pixels changed outside the Retouch mask")
    }

    func testEyeBrightSkipsClosedEyes() throws {
        let f = try fixture("glam-shot_women_before")
        var closed = f.faces[0]
        let upright = try XCTUnwrap(FaceFrame(closed, size: f.size))
        for keyPath in [\FaceLandmarks.leftEye, \FaceLandmarks.rightEye] {
            // Flatten each eye along the face's own vertical axis (the face is tilted).
            let eye = closed[keyPath: keyPath].map(upright.local)
            let midY = eye.map(\.y).reduce(0, +) / CGFloat(eye.count)
            closed[keyPath: keyPath] = eye.map { p in
                let w = upright.world(CGPoint(x: p.x, y: midY + (p.y - midY) * 0.15))
                return CGPoint(x: w.x / f.size.width, y: w.y / f.size.height)
            }
            closed[keyPath: keyPath == \FaceLandmarks.leftEye ? \FaceLandmarks.leftPupil : \FaceLandmarks.rightPupil] = nil
        }
        let frame = try XCTUnwrap(FaceFrame(closed, size: f.size))
        let model = try XCTUnwrap(RetouchMask.build(closed, photoSize: f.size, pixels: nil))
        XCTAssertTrue(model.eyeOpening.allSatisfy { $0 < BeautifyTuning.closedEyeRatio })
        let all = BeautifyFaces(faces: [closed], retouch: [model])
        let before = Luma(f.input, context), after = Luma(render(f, [.eyeBright: 100], all: all), context)
        let eye = FaceLandmarks.pixel(try XCTUnwrap(FaceLandmarks.centroid(closed.leftEye)), in: f.size)
        let area = CGRect(x: eye.x - 0.1 * frame.width, y: eye.y - 0.05 * frame.width, width: 0.2 * frame.width, height: 0.1 * frame.width)
        XCTAssertTrue(before.points(in: area).allSatisfy { before.rgb($0) == after.rgb($0) }, "closed eyes brightened")
        // Open (the real landmarks): Eye Bright does change the eye.
        let open = Luma(render(f, [.eyeBright: 100]), context)
        XCTAssertTrue(before.points(in: area).contains { before.rgb($0) != open.rgb($0) })
    }

    /// The same edit at preview size and at 2.5× (radii follow the face width): the change, smoothed and brought to
    /// the same size, matches.
    func testPreviewAndFullResolutionMatch() throws {
        let f = try fixture("glam-shot_women_before")
        let values: [BeautifySlider: Int] = [.smooth: 100, .eyeBags: 100, .eyeBright: 100]
        let k: CGFloat = 2.5
        let big = f.input.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: k, kCIInputAspectRatioKey: 1])
        let bigCropped = big.cropped(to: CGRect(x: 0, y: 0, width: (f.size.width * k).rounded(.down), height: (f.size.height * k).rounded(.down)))
        let smallChange = change(render(f, values), f.input, sigma: 2)
        let bigChange = change(render(f, values, input: bigCropped), bigCropped, sigma: 2 * k)
            .applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: 1 / k, kCIInputAspectRatioKey: 1])
        let a = Luma(smallChange, context), b = Luma(bigChange.cropped(to: smallChange.extent), context)
        let points = a.points(in: f.region.insetBy(dx: 4, dy: 4))
        let meanA = points.map { Double(a.value($0)) }.reduce(0, +) / Double(points.count)
        let error = points.map { Double(abs(a.value($0) - b.value($0))) }.reduce(0, +) / Double(points.count)
        print("RETOUCH_CONSISTENCY mean change \(String(format: "%.2f", meanA)) mean difference \(String(format: "%.2f", error)) (8-bit, ×8)")
        XCTAssertLessThan(error, max(meanA * 0.35, 0.5))
    }

    // MARK: Helpers

    /// |output − input| × 8, smoothed by `sigma`.
    private func change(_ output: CIImage, _ input: CIImage, sigma: CGFloat) -> CIImage {
        output.applyingFilter("CIDifferenceBlendMode", parameters: [kCIInputBackgroundImageKey: input])
            .applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: 8, y: 0, z: 0, w: 0),
                                                          "inputGVector": CIVector(x: 0, y: 8, z: 0, w: 0),
                                                          "inputBVector": CIVector(x: 0, y: 0, z: 8, w: 0)])
            .clampedToExtent().applyingGaussianBlur(sigma: sigma).cropped(to: input.extent)
    }

    private func grid(_ rect: CGRect) -> [CGPoint] {
        stride(from: rect.minY, to: rect.maxY, by: 1).flatMap { y in stride(from: rect.minX, to: rect.maxX, by: 1).map { CGPoint(x: $0, y: y) } }
    }
}

/// 8-bit sRGB pixels of a rendered image, addressed in Core Image coordinates (origin bottom left).
private struct Luma {
    let width: Int, height: Int
    let bytes: [UInt8]

    init(_ image: CIImage, _ context: CIContext) {
        width = Int(image.extent.width)
        height = Int(image.extent.height)
        var out = [UInt8](repeating: 0, count: width * height * 4)
        context.render(image, toBitmap: &out, rowBytes: width * 4, bounds: CGRect(x: 0, y: 0, width: width, height: height),
                       format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
        bytes = out
    }

    private func index(_ p: CGPoint) -> Int? {
        let x = Int(p.x), y = height - 1 - Int(p.y)
        guard x >= 0, y >= 0, x < width, y < height else { return nil }
        return (y * width + x) * 4
    }

    func rgb(_ p: CGPoint) -> [UInt8] { index(p).map { Array(bytes[$0..<$0 + 3]) } ?? [] }

    func value(_ p: CGPoint) -> Float {
        guard let i = index(p) else { return 0 }
        return 0.2126 * Float(bytes[i]) + 0.7152 * Float(bytes[i + 1]) + 0.0722 * Float(bytes[i + 2])
    }

    func points(in rect: CGRect) -> [CGPoint] {
        let r = rect.intersection(CGRect(x: 1, y: 1, width: width - 2, height: height - 2))
        guard !r.isNull else { return [] }
        return stride(from: r.minY.rounded(.up), to: r.maxY, by: 1).flatMap { y in
            stride(from: r.minX.rounded(.up), to: r.maxX, by: 1).map { CGPoint(x: $0 + 0.5, y: y + 0.5) }
        }
    }

    /// RMS of the 4-neighbour Laplacian (fine detail) over `points`.
    func laplacianRMS(_ points: [CGPoint]) -> Float {
        let sum = points.reduce(Float(0)) { total, p in
            let l = 4 * value(p) - value(CGPoint(x: p.x - 1, y: p.y)) - value(CGPoint(x: p.x + 1, y: p.y))
                - value(CGPoint(x: p.x, y: p.y - 1)) - value(CGPoint(x: p.x, y: p.y + 1))
            return total + l * l
        }
        return (sum / Float(max(points.count, 1))).squareRoot()
    }
}

/// The cached Retouch mask, read at photo pixels.
private struct MaskReader {
    let model: RetouchFace
    let size: CGSize
    let bytes: [UInt8]

    init(_ model: RetouchFace, size: CGSize) throws {
        self.model = model
        self.size = size
        let w = model.mask.width, h = model.mask.height
        var out = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = try XCTUnwrap(CGContext(data: &out, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        ctx.draw(model.mask, in: CGRect(x: 0, y: 0, width: w, height: h))
        bytes = out
    }

    private func channels(at p: CGPoint) -> [Float] {
        let r = model.region
        let mx = (p.x / size.width - r.minX) / r.width * CGFloat(model.mask.width)
        let my = (p.y / size.height - r.minY) / r.height * CGFloat(model.mask.height)
        let x = Int(mx), y = model.mask.height - 1 - Int(my)
        guard mx >= 0, my >= 0, x < model.mask.width, y >= 0 else { return [0, 0, 0] }
        let i = (y * model.mask.width + x) * 4
        return (0..<3).map { Float(bytes[i + $0]) / 255 }
    }

    func skin(at p: CGPoint) -> Float { channels(at: p)[0] }
    /// Largest channel in a 3×3 mask-pixel neighbourhood (bilinear sampling reaches one pixel out).
    func any(at p: CGPoint) -> Float {
        let step = model.region.width * size.width / CGFloat(model.mask.width)
        return [-1, 0, 1].flatMap { dx in [-1, 0, 1].map { dy in
            channels(at: CGPoint(x: p.x + CGFloat(dx) * step, y: p.y + CGFloat(dy) * step)).max() ?? 0
        } }.max() ?? 0
    }
}

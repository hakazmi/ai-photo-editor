import CoreImage
import XCTest
@testable import Lumo

/// Beautify stage 2: push and directional-scale warps, nose / lips / face-shape tools, presets, the landmark check.
/// Real landmarks: `Fixtures/landmarks-*.json` (Mac-native Vision on two sample photos; the simulator's are unusable).
final class BeautifyStage2Tests: XCTestCase {
    private let context = RenderEngine.shared.context

    // MARK: Warp kinds

    func testPushAndDirectionalScaleAtZeroChangeNothing() throws {
        let c = CGPoint(x: 100, y: 100)
        XCTAssertTrue(WarpOp.push(center: c, radius: 50, by: .zero).isIdentity)
        XCTAssertTrue(WarpOp.scale(center: c, radius: 50, strength: 0, along: CGVector(dx: 1, dy: 0)).isIdentity)
        let input = try XCTUnwrap(BeautifyTests.diskImage(size: CGSize(width: 200, height: 200), center: CGPoint(x: 0.5, y: 0.5), radius: 0.2))
        XCTAssertTrue(LocalWarp.apply([.push(center: c, radius: 50, by: .zero)], to: input) === input)
        let face = try Self.fixture("glam-shot").face
        var state = BeautifyState()
        state[face: 0][.chin] = 40
        state[face: 0][.chin] = 0
        XCTAssertTrue(BeautifyPipeline.apply(state, faces: [face], to: input) === input, "all sliders back at 0 = no warp")
    }

    func testEveryWarpKindAtItsMaximumNeverFolds() {
        let c = CGPoint(x: 200, y: 200), r: CGFloat = 80
        let axis = CGVector(dx: cos(0.4), dy: sin(0.4))
        let edge: CGFloat = 0.33
        var cases: [(String, WarpOp)] = []
        for sign in [-1.0, 1.0] {
            let v = BeautifyTuning.maxPushToRadius * r * sign
            cases.append(("push \(sign)", .push(center: c, radius: r, by: CGVector(dx: v * 0.6, dy: v * 0.8))))
            for (name, change) in [("15%", 0.15), ("12%", 0.12)] {
                let s = BeautifyTuning.scaleStrength(Int(100 * sign), maxChange: change, edge: edge)
                cases.append(("scale \(name) \(sign)", .scale(center: c, radius: r, strength: s)))
                cases.append(("directional \(name) \(sign)", .scale(center: c, radius: r, strength: s, along: axis)))
            }
        }
        for (name, op) in cases {
            let det = minJacobian([op], in: CGRect(x: c.x - r - 4, y: c.y - r - 4, width: 2 * r + 8, height: 2 * r + 8), step: 1)
            XCTAssertGreaterThan(det, 0.2, "\(name) folds (min det \(det))")
        }
    }

    func testNothingOutsideTheRadiusMovesForEveryKind() {
        let c = CGPoint(x: 200, y: 200), r: CGFloat = 60
        let ops: [WarpOp] = [.push(center: c, radius: r, by: CGVector(dx: 15, dy: -10)),
                             .scale(center: c, radius: r, strength: 0.5, along: CGVector(dx: 0.3, dy: 1)),
                             .scale(center: c, radius: r, strength: -0.4)]
        for op in ops {
            for i in 0..<72 {
                let a = CGFloat(i) * .pi / 36
                for t in [1.0, 1.2, 2.0] {
                    let p = CGPoint(x: c.x + cos(a) * r * t, y: c.y + sin(a) * r * t)
                    XCTAssertEqual(LocalWarp.sourcePoint(for: p, ops: [op]), p, "\(op.kind) moved \(p)")
                }
            }
        }
    }

    // MARK: Tools on real faces

    func testEveryToolAtPlusAndMinus100NeverFoldsAndStaysNearTheFace() throws {
        for name in ["glam-shot", "golden-hour"] {
            let (face, size) = try Self.fixture(name)
            let box = CGRect(x: face.bounds.minX * size.width, y: face.bounds.minY * size.height,
                             width: face.bounds.width * size.width, height: face.bounds.height * size.height)
            var settings: [(String, BeautifyState.Face)] = []
            for slider in BeautifySlider.allCases {
                for value in [-100, 100] {
                    var f = BeautifyState.Face()
                    f[slider] = value
                    settings.append(("\(slider) \(value)", f))
                }
            }
            for value in [-100, 100] {
                var f = BeautifyState.Face()
                BeautifySlider.allCases.forEach { f[$0] = value }
                settings.append(("everything \(value)", f))
            }
            for preset in BeautifyPreset.allCases {
                var f = BeautifyState.Face()
                f.apply(preset)
                settings.append(("preset \(preset)", f))
            }
            let region = box.insetBy(dx: -0.4 * box.width, dy: -0.4 * box.height).intersection(CGRect(origin: .zero, size: size))
            for (label, s) in settings {
                let ops = BeautifyPipeline.ops(for: s, face: face, size: size)
                if s.hasShape { XCTAssertFalse(ops.isEmpty, "\(name) \(label): no warp") }
                let det = minJacobian(ops, in: region, step: 2)
                XCTAssertGreaterThan(det, 0.3, "\(name) \(label) folds (min det \(det))")
                // Nothing moves far from the face: 0.75 face widths outside its box stays put.
                let far = box.insetBy(dx: -0.75 * box.width, dy: -0.75 * box.height)
                for p in border(of: far) where CGRect(origin: .zero, size: size).contains(p) {
                    XCTAssertEqual(LocalWarp.sourcePoint(for: p, ops: ops), p, "\(name) \(label) moved \(p) far from the face")
                }
            }
        }
    }

    func testToolsPushTheRightWay() throws {
        let (face, size) = try Self.fixture("glam-shot")
        let frame = try XCTUnwrap(FaceFrame(face, size: size))
        let contour = face.faceContour.map(frame.local)
        let chin = try XCTUnwrap(contour.min { $0.y < $1.y })
        // Slim: the right cheek's content moves toward the centre line, the left one's too.
        let right = try XCTUnwrap(contour.filter { $0.x > frame.midX }.min { abs($0.y - chin.y * 0.6) < abs($1.y - chin.y * 0.6) })
        let left = try XCTUnwrap(contour.filter { $0.x < frame.midX }.min { abs($0.y - chin.y * 0.6) < abs($1.y - chin.y * 0.6) })
        XCTAssertLessThan(motion(.faceWidth, 100, at: right, face, frame).x, -0.5, "slim: right cheek moves in")
        XCTAssertGreaterThan(motion(.faceWidth, 100, at: left, face, frame).x, 0.5, "slim: left cheek moves in")
        XCTAssertGreaterThan(motion(.faceWidth, -100, at: right, face, frame).x, 0.5, "−100 widens")
        XCTAssertLessThan(motion(.vShape, 100, at: right, face, frame).x, -0.5)
        // Chin: + = longer (content moves down the face), − = shorter.
        XCTAssertLessThan(motion(.chin, 100, at: chin, face, frame).y, -0.5)
        XCTAssertGreaterThan(motion(.chin, -100, at: chin, face, frame).y, 0.5)
        // Nose width: a wing point moves out along u for +, in for −.
        let wing = try XCTUnwrap(face.nose.map(frame.local).max { $0.x < $1.x })
        XCTAssertGreaterThan(motion(.noseWidth, 100, at: wing, face, frame).x, 0.2)
        XCTAssertLessThan(motion(.noseWidth, -100, at: wing, face, frame).x, -0.2)
        // Lips plump: the top lip moves up for +; its sideways motion stays tiny.
        let top = try XCTUnwrap(face.outerLips.map(frame.local).max { $0.y < $1.y })
        let plump = motion(.lipsPlump, 100, at: top, face, frame)
        XCTAssertGreaterThan(plump.y, 0.2)
        XCTAssertLessThan(abs(plump.x), abs(plump.y) * 0.5)
    }

    func testDirectionsFollowATiltedFace() throws {
        let (face, size) = try Self.fixture("glam-shot")
        let angle: CGFloat = 20 * .pi / 180
        let tilted = Self.rotated(face, by: angle, size: size)
        let upright = try XCTUnwrap(FaceFrame(face, size: size)), tiltedFrame = try XCTUnwrap(FaceFrame(tilted, size: size))
        XCTAssertEqual(tiltedFrame.roll - upright.roll, angle, accuracy: 0.01)
        for (slider, value) in [(BeautifySlider.faceWidth, 100), (.chin, 100), (.vShape, -100), (.jawline, 100),
                                (.noseWidth, 100), (.lipsPlump, 100), (.noseSize, -100)] {
            var s = BeautifyState.Face()
            s[slider] = value
            let a = BeautifyPipeline.ops(for: s, face: face, size: size)
            let b = BeautifyPipeline.ops(for: s, face: tilted, size: size)
            let pivot = CGPoint(x: face.bounds.midX * size.width, y: face.bounds.midY * size.height)
            var worst: CGFloat = 0, largest: CGFloat = 0
            for p in grid(CGRect(x: face.bounds.minX * size.width, y: face.bounds.minY * size.height,
                                 width: face.bounds.width * size.width, height: face.bounds.height * size.height), step: 6) {
                let q = Self.rotate(p, about: pivot, by: angle)
                let d = displacement(p, a), e = displacement(q, b)
                let expected = CGVector(dx: d.dx * cos(angle) - d.dy * sin(angle), dy: d.dx * sin(angle) + d.dy * cos(angle))
                worst = max(worst, hypot(e.dx - expected.dx, e.dy - expected.dy))
                largest = max(largest, hypot(d.dx, d.dy))
            }
            XCTAssertGreaterThan(largest, 1, "\(slider): no motion")
            XCTAssertLessThan(worst, max(0.1 * largest, 0.3), "\(slider) doesn't follow the tilt (off by \(worst) px)")
        }
    }

    /// The GPU kernel at preview and full size: every output pixel records where it sampled (a float gradient image),
    /// so both sizes must sample the same normalised spot (and agree with the CPU twin).
    func testPreviewAndFullResolutionWarpTheSameSpot() throws {
        let face = try Self.fixture("glam-shot").face
        var state = BeautifyState()
        BeautifySlider.allCases.forEach { state[face: 0][$0] = 100 }
        let probes = [CGPoint(x: 0.45, y: 0.62), CGPoint(x: 0.5, y: 0.55), CGPoint(x: 0.38, y: 0.5), CGPoint(x: 0.6, y: 0.48)]
        var samples: [[CGPoint]] = []
        for size in [CGSize(width: 405, height: 720), CGSize(width: 1215, height: 2160)] {
            let output = BeautifyPipeline.apply(state, faces: [face], to: gradient(size))
            let ops = BeautifyPipeline.ops(for: state, faces: [face], extent: CGRect(origin: .zero, size: size))
            samples.append(try probes.map { n in
                let p = CGPoint(x: (n.x * size.width).rounded() + 0.5, y: (n.y * size.height).rounded() + 0.5)
                let gpu = try read(output, at: p)
                let cpu = LocalWarp.sourcePoint(for: p, ops: ops)
                XCTAssertEqual(gpu.x * size.width, cpu.x, accuracy: 0.6, "GPU vs CPU twin at \(size)")
                XCTAssertEqual(gpu.y * size.height, cpu.y, accuracy: 0.6)
                return gpu
            })
        }
        for (a, b) in zip(samples[0], samples[1]) {
            XCTAssertEqual(a.x, b.x, accuracy: 0.002)
            XCTAssertEqual(a.y, b.y, accuracy: 0.002)
        }
    }

    // MARK: Helpers

    static func fixture(_ name: String) throws -> (face: FaceLandmarks, size: CGSize) {
        let file = ["glam-shot": "glam-shot_women_before", "golden-hour": "golden-hour_men_before"][name] ?? name
        let faces = try XCTUnwrap(Self.fixtureFaces(file))
        let sizes = ["glam-shot": CGSize(width: 608, height: 1080), "golden-hour": CGSize(width: 853, height: 1066)]
        return (try XCTUnwrap(faces.first), try XCTUnwrap(sizes[name]))
    }

    /// Mac-native Vision landmarks saved for a stand-in photo (`Fixtures/landmarks-<photo name>.json`), if any.
    static func fixtureFaces(_ photoName: String) -> [FaceLandmarks]? {
        let url = BeautifyTests.repoRoot.appendingPathComponent("LumoTests/Fixtures/landmarks-\(photoName).json")
        return (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([FaceLandmarks].self, from: $0) }
    }

    /// Smallest Jacobian determinant of the destination → source map over `rect` (≤ 0 = folding).
    private func minJacobian(_ ops: [WarpOp], in rect: CGRect, step: CGFloat) -> CGFloat {
        var worst = CGFloat.infinity
        let h: CGFloat = 0.5
        for p in grid(rect, step: step) {
            let px = LocalWarp.sourcePoint(for: CGPoint(x: p.x + h, y: p.y), ops: ops)
            let mx = LocalWarp.sourcePoint(for: CGPoint(x: p.x - h, y: p.y), ops: ops)
            let py = LocalWarp.sourcePoint(for: CGPoint(x: p.x, y: p.y + h), ops: ops)
            let my = LocalWarp.sourcePoint(for: CGPoint(x: p.x, y: p.y - h), ops: ops)
            let a = (px.x - mx.x) / (2 * h), b = (py.x - my.x) / (2 * h)
            let c = (px.y - mx.y) / (2 * h), d = (py.y - my.y) / (2 * h)
            worst = min(worst, a * d - b * c)
        }
        return worst
    }

    private func grid(_ rect: CGRect, step: CGFloat) -> [CGPoint] {
        stride(from: rect.minY, through: rect.maxY, by: step).flatMap { y in
            stride(from: rect.minX, through: rect.maxX, by: step).map { CGPoint(x: $0, y: y) }
        }
    }

    private func border(of rect: CGRect) -> [CGPoint] {
        stride(from: 0.0, to: 1.0, by: 0.02).flatMap { f -> [CGPoint] in
            [CGPoint(x: rect.minX + f * rect.width, y: rect.minY), CGPoint(x: rect.minX + f * rect.width, y: rect.maxY),
             CGPoint(x: rect.minX, y: rect.minY + f * rect.height), CGPoint(x: rect.maxX, y: rect.minY + f * rect.height)]
        }
    }

    /// Content motion at a point: where the content shown at `p` came from, reversed.
    private func displacement(_ p: CGPoint, _ ops: [WarpOp]) -> CGVector {
        let s = LocalWarp.sourcePoint(for: p, ops: ops)
        return CGVector(dx: p.x - s.x, dy: p.y - s.y)
    }

    /// Content motion of one slider at a face-local point, in face-local axes (x along u, y along v).
    private func motion(_ slider: BeautifySlider, _ value: Int, at local: CGPoint, _ face: FaceLandmarks, _ frame: FaceFrame) -> CGPoint {
        var s = BeautifyState.Face()
        s[slider] = value
        let d = displacement(frame.world(local), BeautifyPipeline.ops(for: s, face: face, size: frame.size))
        return CGPoint(x: d.dx * frame.u.dx + d.dy * frame.u.dy, y: d.dx * frame.v.dx + d.dy * frame.v.dy)
    }

    static func rotate(_ p: CGPoint, about c: CGPoint, by a: CGFloat) -> CGPoint {
        let dx = p.x - c.x, dy = p.y - c.y
        return CGPoint(x: c.x + dx * cos(a) - dy * sin(a), y: c.y + dx * sin(a) + dy * cos(a))
    }

    /// `face` rotated in pixel space round its box centre (the box keeps its size).
    static func rotated(_ face: FaceLandmarks, by a: CGFloat, size: CGSize) -> FaceLandmarks {
        let c = CGPoint(x: face.bounds.midX * size.width, y: face.bounds.midY * size.height)
        func r(_ n: CGPoint) -> CGPoint {
            let p = Self.rotate(CGPoint(x: n.x * size.width, y: n.y * size.height), about: c, by: a)
            return CGPoint(x: p.x / size.width, y: p.y / size.height)
        }
        var out = face
        out.leftEye = face.leftEye.map(r)
        out.rightEye = face.rightEye.map(r)
        out.leftPupil = face.leftPupil.map(r)
        out.rightPupil = face.rightPupil.map(r)
        out.nose = face.nose.map(r)
        out.noseCrest = face.noseCrest.map(r)
        out.medianLine = face.medianLine.map(r)
        out.outerLips = face.outerLips.map(r)
        out.innerLips = face.innerLips.map(r)
        out.faceContour = face.faceContour.map(r)
        out.allPoints = face.allPoints.map(r)
        return out
    }

    /// Float image whose red = x / width and green = y / height at every pixel centre (no colour management).
    private func gradient(_ size: CGSize) -> CIImage {
        let w = Int(size.width), h = Int(size.height)
        var pixels = [Float](repeating: 1, count: w * h * 4)
        for y in 0..<h {
            for x in 0..<w {
                let i = ((h - 1 - y) * w + x) * 4   // rows top first; CI y is up
                pixels[i] = (Float(x) + 0.5) / Float(w)
                pixels[i + 1] = (Float(y) + 0.5) / Float(h)
                pixels[i + 2] = 0
            }
        }
        let data = pixels.withUnsafeBufferPointer { Data(buffer: $0) }
        return CIImage(bitmapData: data, bytesPerRow: w * 16, size: size, format: .RGBAf, colorSpace: nil)
    }

    private func read(_ image: CIImage, at p: CGPoint) throws -> CGPoint {
        var px = [Float](repeating: 0, count: 4)
        context.render(image, toBitmap: &px, rowBytes: 16, bounds: CGRect(x: floor(p.x), y: floor(p.y), width: 1, height: 1),
                       format: .RGBAf, colorSpace: nil)
        return CGPoint(x: CGFloat(px[0]), y: CGFloat(px[1]))
    }
}

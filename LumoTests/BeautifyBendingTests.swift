import CoreGraphics
import XCTest
@testable import Lumo

/// How far the face-shape tools move the background beside the jaw (Mac landmarks of the stand-in photos).
final class BeautifyBendingTests: XCTestCase {
    /// Background bending beside the face: with Slim, V-shape and Jawline at +100, how far points OUTSIDE the jaw
    /// contour move (6 / 10 / 15% of the face width out; the chin centre and the Chin tool, which moves the neck by
    /// design, are left out). Nothing may move 20% out. Prints `BEAUTIFY_BENDING` per photo.
    func testBackgroundBendingOutsideTheJaw() throws {
        for name in BeautifyBenchmarkTests.standIns {
            guard let face = BeautifyStage2Tests.fixtureFaces(name)?.first else { continue }
            let url = BeautifyTests.repoRoot.appendingPathComponent("Lumo/Resources/SampleLooks/\(name).jpg")
            let size = try XCTUnwrap(FilterPhoto(url: url)).pixelSize
            let frame = try XCTUnwrap(FaceFrame(face, size: size))
            var s = BeautifyState.Face()
            [BeautifySlider.faceWidth, .vShape, .jawline].forEach { s[$0] = 100 }
            let ops = BeautifyPipeline.ops(for: s, face: face, size: size)
            let contour = BeautifyPipeline.resample(face.faceContour.map(frame.local), spacing: frame.width * 0.01)
            var line = "BEAUTIFY_BENDING \(name) radius \(BeautifyTuning.contourRadiusToFaceWidth):"
            var worstAt20: CGFloat = 0
            for out in [0.06, 0.10, 0.15, 0.20] as [CGFloat] {
                var worst: CGFloat = 0
                for (i, p) in contour.enumerated() where i > 0 && i < contour.count - 1 && abs(p.x - frame.midX) > 0.15 * frame.width {
                    let a = contour[i - 1], b = contour[i + 1]
                    var n = CGPoint(x: b.y - a.y, y: -(b.x - a.x))   // normal; flip to point away from the face
                    let len = hypot(n.x, n.y)
                    guard len > 0 else { continue }
                    n = CGPoint(x: n.x / len, y: n.y / len)
                    if n.x * (p.x - frame.midX) + n.y * (p.y - (contour.map(\.y).min()! / 2)) < 0 { n = CGPoint(x: -n.x, y: -n.y) }
                    let q = CGPoint(x: p.x + n.x * out * frame.width, y: p.y + n.y * out * frame.width)
                    let world = frame.world(q)
                    let src = LocalWarp.sourcePoint(for: world, ops: ops)
                    worst = max(worst, hypot(world.x - src.x, world.y - src.y))
                }
                line += String(format: " %.0f%% out %.2f px (%.2f%% of W)", out * 100, worst, worst / frame.width * 100)
                if out == 0.20 { worstAt20 = worst }
            }
            print(line)
            XCTAssertLessThan(worstAt20, 0.01, "\(name): background 20% of W outside the jaw moved")
        }
    }
}

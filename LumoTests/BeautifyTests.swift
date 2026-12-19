import CoreImage
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import Lumo

/// Beautify stage 1: the warp maths (eye corners land at ±15%, no folding, nothing moves outside the radius), strength
/// 0 is bit-identical, preview and full resolution make the same relative change, and landmarks map to the upright
/// photo for every EXIF orientation.
final class BeautifyTests: XCTestCase {
    private let context = RenderEngine.shared.context

    static var repoRoot: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    }

    // MARK: Maths

    func testEyeSizeMovesTheEyeCornersToTheTargetSize() {
        let width: CGFloat = 100, center = CGPoint(x: 500, y: 400)
        for value in [-100, -50, -10, 10, 50, 100] {
            let op = WarpOp.scale(center: center, radius: width * BeautifyTuning.eyeRadiusToWidth,
                                  strength: BeautifyTuning.eyeStrength(value))
            let k = 1 + BeautifyTuning.maxEyeSizeChange * CGFloat(value) / 100
            // The destination pixel at k × half-width samples the source eye corner (half-width).
            let source = LocalWarp.sourcePoint(for: CGPoint(x: center.x + k * width / 2, y: center.y), ops: [op])
            XCTAssertEqual(source.x - center.x, width / 2, accuracy: 1e-6, "value \(value)")
        }
        XCTAssertEqual(BeautifyTuning.eyeStrength(0), 0)
        XCTAssertEqual(BeautifyTuning.eyeStrength(250), BeautifyTuning.eyeStrength(100), "clamped to ±100")
    }

    func testTheRadialMapNeverFoldsAndNothingMovesOutsideTheRadius() {
        let center = CGPoint(x: 0, y: 0), radius: CGFloat = 160
        for value in [-100, 100] {
            let op = WarpOp.scale(center: center, radius: radius, strength: BeautifyTuning.eyeStrength(value))
            var last: CGFloat = 0
            for step in 1...400 {
                let r = radius * CGFloat(step) / 400
                let mapped = LocalWarp.sourcePoint(for: CGPoint(x: r, y: 0), ops: [op]).x
                XCTAssertGreaterThan(mapped, last, "monotonic (no fold) at r = \(r), value \(value)")
                last = mapped
            }
            for r in [radius, radius * 1.01, radius * 3] {
                let p = CGPoint(x: r * 0.6, y: r * 0.8)
                XCTAssertEqual(LocalWarp.sourcePoint(for: p, ops: [op]), p, "outside the radius nothing moves")
            }
        }
    }

    func testOnlyNonZeroEyesBecomeWarps() {
        let face = Self.syntheticFace(center: CGPoint(x: 0.3, y: 0.6), eyeWidth: 0.1)
        var state = BeautifyState()
        XCTAssertTrue(BeautifyPipeline.ops(for: state, faces: [face], extent: CGRect(x: 0, y: 0, width: 1000, height: 1000)).isEmpty)
        state[face: 0].setEyeSize(40, side: .left)
        let ops = BeautifyPipeline.ops(for: state, faces: [face], extent: CGRect(x: 0, y: 0, width: 1000, height: 1000))
        XCTAssertEqual(ops.count, 1, "right eye at 0: no op")
        XCTAssertEqual(ops[0].radius, 100 * BeautifyTuning.eyeRadiusToWidth, accuracy: 1e-6)
        state[face: 0].setEyeSize(0, side: .both)
        XCTAssertTrue(state.isEmpty, "all back to 0 = nothing stored")
        state[face: 3].setEyeSize(50, side: .both)
        XCTAssertTrue(BeautifyPipeline.ops(for: state, faces: [face], extent: CGRect(x: 0, y: 0, width: 10, height: 10)).isEmpty,
                      "a face index the photo doesn't have is ignored")
    }

    func testBothShowsTheSharedValueOrTheAverage() {
        var face = BeautifyState.Face()
        face.setEyeSize(30, side: .both)
        XCTAssertEqual(face.eyeSize(.both), 30)
        face.setEyeSize(-10, side: .right)
        XCTAssertEqual(face.eyeSize(.left), 30)
        XCTAssertEqual(face.eyeSize(.right), -10)
        XCTAssertEqual(face.eyeSize(.both), 10)
    }

    // MARK: Rendering

    func testStrengthZeroIsBitIdentical() throws {
        let size = CGSize(width: 640, height: 480)
        let input = try XCTUnwrap(Self.diskImage(size: size, center: CGPoint(x: 0.5, y: 0.5), radius: 0.1))
        let face = Self.syntheticFace(center: CGPoint(x: 0.5, y: 0.5), eyeWidth: 0.2)
        // Value 0: the pipeline returns its input untouched.
        XCTAssertTrue(BeautifyPipeline.apply(BeautifyState(), faces: [face], to: input) === input)
        // A kernel pass whose op misses every pixel samples each pixel exactly: identical bytes.
        let miss = WarpOp.scale(center: CGPoint(x: -5000, y: -5000), radius: 100, strength: 0.15)
        let warped = LocalWarp.apply([miss], to: input)
        XCTAssertFalse(warped === input, "the kernel ran")
        XCTAssertEqual(try bytes(warped), try bytes(input))
        XCTAssertNotNil(LocalWarp.kernel, "Metal warp kernel loads from default.metallib")
    }

    func testPreviewAndFullResolutionMakeTheSameRelativeChange() throws {
        let center = CGPoint(x: 0.42, y: 0.55), eyeWidth: CGFloat = 0.12
        let face = Self.syntheticFace(center: center, eyeWidth: eyeWidth)
        for value in [100, -100, 50] {
            var state = BeautifyState()
            state[face: 0].setEyeSize(value, side: .left)
            var radii: [CGFloat] = []
            for side in [480.0, 2400.0] {
                let size = CGSize(width: side, height: side * 0.75)
                // Disk = the eye out to its corners (half the eye width, in pixels of the long side).
                let input = try XCTUnwrap(Self.diskImage(size: size, center: center, radius: eyeWidth / 2))
                let output = BeautifyPipeline.apply(state, faces: [face], to: input)
                radii.append(try darkRadius(output, size: size) / size.width)
            }
            let k = 1 + BeautifyTuning.maxEyeSizeChange * CGFloat(value) / 100
            let expected = eyeWidth / 2 * k
            print("BEAUTIFY_CONSISTENCY value \(value): preview \(radii[0]) full \(radii[1]) expected \(expected)")
            XCTAssertEqual(radii[0], radii[1], accuracy: expected * 0.02, "same relative change at both sizes")
            XCTAssertEqual(radii[1], expected, accuracy: expected * 0.02, "the eye grows / shrinks by the target")
        }
    }

    // MARK: Orientation

    /// Every EXIF orientation (incl. mirrored) gives the same faces in upright, normalised coordinates. On the
    /// simulator Vision's landmark points are unreliable (they change run to run), so there the face box carries the
    /// check; on a device the eye centres are compared too.
    func testLandmarksMapToTheUprightPhotoForEveryOrientation() throws {
        let url = Self.repoRoot.appendingPathComponent("Lumo/Resources/SampleLooks/night-flash_women_before.jpg")
        let upright = try XCTUnwrap(FilterPhoto(url: url)?.decode(maxSide: 1024))
        let reference = try XCTUnwrap(FaceDetector.detect(in: upright).first, "a face in the sample")
        let refSize = CGSize(width: upright.width, height: upright.height)
        let unit = CGSize(width: 1, height: 1)

        let orientations: [CGImagePropertyOrientation] = [.up, .down, .left, .right, .upMirrored, .downMirrored,
                                                          .leftMirrored, .rightMirrored]
        for orientation in orientations {
            let file = try Self.writeJPEG(upright, storedAs: orientation)
            defer { try? FileManager.default.removeItem(at: file) }
            let photo = try XCTUnwrap(FilterPhoto(url: file))
            XCTAssertEqual(photo.orientation, orientation)
            XCTAssertEqual(photo.pixelSize, refSize, "\(orientation): upright size")
            let face = try XCTUnwrap(FaceDetector.detect(photo: photo).faces.first, "\(orientation): face found")
            let tolerance = 0.02
            XCTAssertEqual(face.bounds.midX, reference.bounds.midX, accuracy: tolerance, "\(orientation) face x")
            XCTAssertEqual(face.bounds.midY, reference.bounds.midY, accuracy: tolerance, "\(orientation) face y")
            XCTAssertEqual(face.bounds.width, reference.bounds.width, accuracy: tolerance, "\(orientation) face width")
            #if !targetEnvironment(simulator)
            for side in [FaceLandmarks.Side.left, .right] {
                let a = try XCTUnwrap(face.eye(side, in: unit)).center, b = try XCTUnwrap(reference.eye(side, in: unit)).center
                XCTAssertEqual(a.x, b.x, accuracy: 0.01, "\(orientation) \(side) eye x")
                XCTAssertEqual(a.y, b.y, accuracy: 0.01, "\(orientation) \(side) eye y")
            }
            #endif
        }
    }

    /// Normalised landmarks in pixels of the upright photo at any size: the same relative place at 400 px and
    /// 4000 px, y up (Core Image), so preview and save warp the same spot.
    func testEyeGeometryScalesWithTheImage() throws {
        let face = Self.syntheticFace(center: CGPoint(x: 0.3, y: 0.6), eyeWidth: 0.08)
        let small = try XCTUnwrap(face.eye(.left, in: CGSize(width: 400, height: 500)))
        let large = try XCTUnwrap(face.eye(.left, in: CGSize(width: 4000, height: 5000)))
        XCTAssertEqual(large.center.x, small.center.x * 10, accuracy: 1e-6)
        XCTAssertEqual(large.center.y, small.center.y * 10, accuracy: 1e-6)
        XCTAssertEqual(large.width, small.width * 10, accuracy: 1e-6)
        XCTAssertEqual(small.center.y, 300, accuracy: 1e-6, "0.6 of 500, measured from the bottom")
    }

    func testNormalisedPointsMapToPixelsAndViewCoordinates() {
        let p = CGPoint(x: 0.25, y: 0.8)
        XCTAssertEqual(FaceLandmarks.pixel(p, in: CGSize(width: 4000, height: 3000)), CGPoint(x: 1000, y: 2400), "Core Image: y up")
        XCTAssertEqual(FaceLandmarks.viewPoint(p, in: CGRect(x: 10, y: 20, width: 200, height: 100)), CGPoint(x: 60, y: 40),
                       "view: y down from the photo's top")
    }

    // MARK: Helpers

    /// A face whose LEFT eye spans `eyeWidth` (fraction of the image width) round `center`; the right eye far away.
    static func syntheticFace(center: CGPoint, eyeWidth: CGFloat) -> FaceLandmarks {
        func eye(_ c: CGPoint) -> [CGPoint] {
            [CGPoint(x: c.x - eyeWidth / 2, y: c.y), CGPoint(x: c.x, y: c.y + 0.001), CGPoint(x: c.x + eyeWidth / 2, y: c.y),
             CGPoint(x: c.x, y: c.y - 0.001)]
        }
        let right = CGPoint(x: min(center.x + 0.45, 0.98), y: center.y)
        return FaceLandmarks(bounds: CGRect(x: center.x - 0.1, y: center.y - 0.2, width: 0.6, height: 0.4),
                             leftEye: eye(center), rightEye: eye(right), leftPupil: nil, rightPupil: nil,
                             allPoints: eye(center) + eye(right))
    }

    /// White image with a black disk (`radius` as a fraction of the width), drawn at `size` directly (not resampled).
    static func diskImage(size: CGSize, center: CGPoint, radius: CGFloat) -> CIImage? {
        let w = Int(size.width), h = Int(size.height)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(origin: .zero, size: size))
        ctx.setFillColor(gray: 0, alpha: 1)
        let r = radius * size.width
        ctx.fillEllipse(in: CGRect(x: center.x * size.width - r, y: center.y * size.height - r, width: 2 * r, height: 2 * r))
        return ctx.makeImage().map { CIImage(cgImage: $0) }
    }

    private func bytes(_ image: CIImage) throws -> [UInt8] {
        let w = Int(image.extent.width), h = Int(image.extent.height)
        var out = [UInt8](repeating: 0, count: w * h * 4)
        context.render(image, toBitmap: &out, rowBytes: w * 4, bounds: image.extent, format: .RGBA8,
                       colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        return out
    }

    /// Radius (pixels) of the dark area, from its coverage (anti-aliased edges count by darkness).
    private func darkRadius(_ image: CIImage, size: CGSize) throws -> CGFloat {
        let pixels = try bytes(image)
        var area: Double = 0
        for i in stride(from: 0, to: pixels.count, by: 4) { area += 1 - Double(pixels[i + 1]) / 255 }
        return CGFloat((area / .pi).squareRoot())
    }

    /// `image` (upright) stored with EXIF `orientation`: the pixels are turned so that displaying them with that tag
    /// gives `image` back.
    static func writeJPEG(_ image: CGImage, storedAs orientation: CGImagePropertyOrientation) throws -> URL {
        let inverse: CGImagePropertyOrientation = switch orientation {
        case .left: .right
        case .right: .left
        default: orientation   // up, down and the mirrored ones are their own inverse
        }
        let raw = CIImage(cgImage: image).oriented(inverse)
        let ctx = CIContext()
        let stored = try XCTUnwrap(ctx.createCGImage(raw, from: raw.extent))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("orient-\(orientation.rawValue)-\(UUID().uuidString).jpg")
        let dest = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, stored, [kCGImagePropertyOrientation: orientation.rawValue,
                                                  kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return url
    }
}

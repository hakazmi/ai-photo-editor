import CoreImage
import ImageIO
import Metal
import QuartzCore
import UniformTypeIdentifiers
import XCTest
@testable import Lumo

/// Beautify on real photos: every file in `beautify-test-photos/` (repo root, git-ignored, never bundled) — or, while
/// that folder is missing, stand-in portraits from the app's sample looks — plus a synthetic 48 MP portrait.
/// Prints `BEAUTIFY_TIMING` lines: detection and Retouch mask building per photo, preview frame time with every
/// tool active (Retouch included) while a slider moves, full-resolution save with every tool at +100 / 100.
/// Mac landmarks for a test photo: `beautify-test-photos/<photo>.json` (tools/beautify_landmarks.swift). (Simulator numbers run on the Mac's GPU: they are not iPhone timings.)
final class BeautifyBenchmarkTests: XCTestCase {
    static let standIns = ["night-flash_women_before", "golden-hour_men_before", "glam-shot_women_before",
                           "dive-bar_men_before", "soft-sunlight_women_before", "k-pop-idol_men_before"]

    /// The test photos (sorted), or the stand-ins.
    static func testPhotos() -> (urls: [URL], fromTestFolder: Bool) {
        let folder = BeautifyTests.repoRoot.appendingPathComponent("beautify-test-photos")
        let exts: Set<String> = ["jpg", "jpeg", "heic", "png"]
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { exts.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        if !files.isEmpty { return (files, true) }
        let samples = BeautifyTests.repoRoot.appendingPathComponent("Lumo/Resources/SampleLooks")
        return (standIns.map { samples.appendingPathComponent("\($0).jpg") }, false)
    }

    func testDetectPreviewAndSaveOnEveryTestPhoto() async throws {
        let (urls, fromFolder) = Self.testPhotos()
        print("BEAUTIFY_TIMING source: \(fromFolder ? "beautify-test-photos/" : "stand-ins (beautify-test-photos/ missing)")")
        _ = FaceDetector.detect(photo: try XCTUnwrap(FilterPhoto(url: urls[0])))   // warm Vision up (first-load cost)
        var failures: [String] = []
        for url in urls + [try Self.synthetic48MP()] {
            let name = url.lastPathComponent
            let photo = try XCTUnwrap(FilterPhoto(url: url), name)
            let detection = FaceDetector.detect(photo: photo)
            // The simulator's landmark points are scrambled: use the Mac-detected ones when saved for this photo.
            let stem = url.deletingPathExtension().lastPathComponent
            let sibling = url.deletingPathExtension().appendingPathExtension("json")   // beautify-test-photos/<photo>.json
            let landmarks = (try? Data(contentsOf: sibling)).flatMap { try? JSONDecoder().decode([FaceLandmarks].self, from: $0) }
                ?? BeautifyStage2Tests.fixtureFaces(stem == "beautify-48mp" ? "night-flash_women_before" : stem)
            photo.faces = landmarks ?? detection.faces
            _ = photo.retouchFaces()   // Retouch masks (cached on the photo, like after detection in the editor)
            let maskMs = photo.retouchBuildMilliseconds
            guard !detection.faces.isEmpty else {
                failures.append(name)
                print("BEAUTIFY_TIMING \(name): \(Int(photo.pixelSize.width))x\(Int(photo.pixelSize.height)) NO FACE (detect \(Self.ms(detection.milliseconds)))")
                continue
            }
            let frame = try previewFrameTime(photo, moving: .faceWidth)
            let retouchDrag = try previewFrameTime(photo, moving: .smooth)
            var state = EditState.original
            BeautifySlider.allCases.forEach { state.beautify[face: 0][$0] = 100 }
            let ops = BeautifyPipeline.ops(for: state.beautify, faces: photo.faces, extent: CGRect(origin: .zero, size: photo.pixelSize))
            let export = try await RenderEngine.shared.export(original: photo, state: state)
            try? FileManager.default.removeItem(at: export.url)
            print("BEAUTIFY_TIMING \(name): \(Int(photo.pixelSize.width))x\(Int(photo.pixelSize.height)) faces \(detection.faces.count) " +
                  "\(landmarks == nil ? "simulator" : "Mac") landmarks, \(ops.count) warps in \((ops.count + LocalWarp.opsPerPass - 1) / LocalWarp.opsPerPass) passes, " +
                  "detect \(Self.ms(detection.milliseconds)) masks \(Self.ms(maskMs)) shape drag avg \(Self.ms(frame.average)) worst \(Self.ms(frame.worst)) retouch drag avg \(Self.ms(retouchDrag.average)) worst \(Self.ms(retouchDrag.worst)) " +
                  "save \(Self.ms(export.milliseconds)) (\(Int(export.pixelSize.width))x\(Int(export.pixelSize.height)))")
        }
        if !failures.isEmpty { print("BEAUTIFY_TIMING no face found: \(failures.joined(separator: ", "))") }
        XCTAssertTrue(failures.isEmpty || fromFolder, "every stand-in portrait has a face (the face box is reliable on the simulator)")
    }

    /// 60 draws at an iPhone 17 editor photo size (1206 × 1500 px) with EVERY Beautify tool active and one slider
    /// moving every frame, like a drag (each frame re-warps; nothing is cached between slider values).
    private func previewFrameTime(_ photo: FilterPhoto, moving: BeautifySlider) throws -> (average: Double, worst: Double) {
        let compositor = try XCTUnwrap(PreviewCompositor(photo: photo))
        let layer = CAMetalLayer()
        layer.device = compositor.device
        layer.pixelFormat = .bgra8Unorm
        layer.framebufferOnly = false
        layer.colorspace = compositor.colorSpace
        let size = CGSize(width: 1206, height: 1500)
        layer.drawableSize = size
        let aspect = photo.pixelSize.width / photo.pixelSize.height
        let fitted = size.width / size.height > aspect ? CGSize(width: size.height * aspect, height: size.height)
                                                       : CGSize(width: size.width, height: size.width / aspect)
        let viewport = PreviewCompositor.Viewport(size: size, fitted: fitted)
        var state = EditState.original
        var times: [Double] = []
        for i in 0..<61 {
            let value = moving.isBipolar ? -100 + (i * 7) % 201 : (i * 7) % 101
            BeautifySlider.allCases.forEach { state.beautify[face: 0][$0] = $0 == moving ? value : 100 }
            guard let drawable = layer.nextDrawable() else { continue }
            let done = DispatchSemaphore(value: 0)
            let start = ContinuousClock.now
            compositor.draw(state, showOriginal: false, viewport: viewport, to: drawable, present: false) { done.signal() }
            done.wait()
            if i > 0 { times.append(start.duration(to: .now).milliseconds) }   // the first draw builds the source cache
        }
        compositor.releaseCaches()
        return (times.reduce(0, +) / Double(max(times.count, 1)), times.max() ?? 0)
    }

    private static func ms(_ value: Double) -> String { String(format: "%.1f ms", value) }

    /// A 6048 × 8064 (48 MP) portrait: a sample face upscaled, written once to the temp directory.
    static func synthetic48MP() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("beautify-48mp.jpg")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        let source = BeautifyTests.repoRoot.appendingPathComponent("Lumo/Resources/SampleLooks/night-flash_women_before.jpg")
        let image = try XCTUnwrap(FilterPhoto(url: source)?.decode(maxSide: 1080))
        let input = CIImage(cgImage: image)
        let target = CGSize(width: 6048, height: 8064)
        let scaled = input.transformed(by: CGAffineTransform(scaleX: target.width / input.extent.width,
                                                             y: target.height / input.extent.height))
        let ctx = RenderEngine.shared.context
        try ctx.writeJPEGRepresentation(of: scaled.cropped(to: CGRect(origin: .zero, size: target)), to: url,
                                        colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                                        options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.9])
        return url
    }
}

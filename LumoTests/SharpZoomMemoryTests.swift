import CoreImage
import Darwin
import Metal
import QuartzCore
import XCTest
@testable import Lumo

/// Sharp zoom on a 48 MP (8064 × 6048) photo: the original is decoded once at ≤ 4096px, pans crop from that copy,
/// and everything is released on zoom-out. Prints `ZOOM_MEMORY` (peak footprint) and `ZOOM_PAN` (timings).
final class SharpZoomMemoryTests: XCTestCase {
    private let engine = RenderEngine.shared

    /// The process's physical footprint (what jetsam counts), in MB.
    private static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }

    /// Samples the footprint every 2 ms on a background thread; `stop()` returns the peak.
    private final class PeakSampler: @unchecked Sendable {
        private let lock = NSLock()
        private var peak = 0.0
        private var running = true

        init() {
            Thread.detachNewThread { [self] in
                while lock.withLock({ running }) {
                    let now = SharpZoomMemoryTests.footprintMB()
                    lock.withLock { peak = max(peak, now) }
                    usleep(2_000)
                }
            }
        }

        func stop() -> Double {
            lock.withLock { running = false; return peak }
        }
    }

    /// An 8064 × 6048 JPEG of noise over gradients, written once to the temp directory (generated in tiles so the
    /// generator itself stays small).
    private func synthetic48MP() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sharp-zoom-48mp.jpg")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        let w = 8064, h = 6048
        let noise = CIFilter(name: "CIRandomGenerator")!.outputImage!
            .applyingFilter("CIColorMatrix", parameters: ["inputRVector": CIVector(x: 0.2, y: 0, z: 0, w: 0),
                                                         "inputGVector": CIVector(x: 0, y: 0.2, z: 0, w: 0),
                                                         "inputBVector": CIVector(x: 0, y: 0, z: 0.2, w: 0)])
        let gradient = CIFilter(name: "CILinearGradient", parameters: [
            "inputPoint0": CIVector(x: 0, y: 0), "inputPoint1": CIVector(x: CGFloat(w), y: CGFloat(h)),
            "inputColor0": CIColor(red: 0.25, green: 0.35, blue: 0.6), "inputColor1": CIColor(red: 0.85, green: 0.6, blue: 0.4),
        ])!.outputImage!
        let image = noise.applyingFilter("CIAdditionCompositing", parameters: [kCIInputBackgroundImageKey: gradient])
            .cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        try engine.context.writeJPEGRepresentation(of: image, to: url, colorSpace: space,
                                                   options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.9])
        return url
    }

    private func layer(_ size: CGSize, _ compositor: PreviewCompositor) -> CAMetalLayer {
        let layer = CAMetalLayer()
        layer.device = compositor.device
        layer.pixelFormat = .bgra8Unorm
        layer.framebufferOnly = false
        layer.colorspace = compositor.colorSpace
        layer.drawableSize = size
        return layer
    }

    private func draw(_ compositor: PreviewCompositor, _ state: EditState, _ viewport: PreviewCompositor.Viewport,
                      into layer: CAMetalLayer) {
        guard let drawable = layer.nextDrawable() else { return XCTFail("no drawable") }
        let done = DispatchSemaphore(value: 0)
        XCTAssertTrue(compositor.draw(state, showOriginal: false, viewport: viewport, to: drawable, present: false) { done.signal() })
        done.wait()
    }

    func test48MPZoomDecodesOnceAndPansFromIt() async throws {
        let url = try synthetic48MP()
        let photo = try XCTUnwrap(FilterPhoto(url: url))
        XCTAssertEqual(photo.pixelSize, CGSize(width: 8064, height: 6048))
        let compositor = try XCTUnwrap(PreviewCompositor(photo: photo, engine: engine))
        let state = EditState(filterId: "coast", intensity: 0.8, adjustments: [.exposure: 15, .vignette: 40, .sharpen: 30])

        let size = CGSize(width: 1110, height: 1410)
        let fitted = CGSize(width: 1110, height: 833)
        let target = layer(size, compositor)
        draw(compositor, state, .init(size: size, fitted: fitted), into: target)   // working image + filter stage
        let baseline = Self.footprintMB()

        let sampler = PeakSampler()
        var viewport = PreviewCompositor.Viewport(size: size, fitted: fitted, zoom: 3)
        let firstStart = Date()
        draw(compositor, state, viewport, into: target)
        await compositor.waitForSharpRegion()
        let firstMs = Date().timeIntervalSince(firstStart) * 1000 - 120   // minus the settle debounce
        let source = try XCTUnwrap(compositor.zoomSourceLock.withLock { compositor.zoomSource })
        XCTAssertLessThanOrEqual(max(source.extent.width, source.extent.height), 4096)

        // Pans: each settles into a new region cropped from the same source (no new decode).
        var panRegionMs: [Double] = []
        var panDrawMs: [Double] = []
        for step in 1...6 {
            viewport.offset = CGSize(width: CGFloat(step % 2 == 0 ? 1 : -1) * 900, height: CGFloat(step) * 120 - 400)
            let start = Date()
            draw(compositor, state, viewport, into: target)          // upscaled + partial sharp while the region builds
            panDrawMs.append(Date().timeIntervalSince(start) * 1000)
            await compositor.waitForSharpRegion()
            panRegionMs.append(Date().timeIntervalSince(start) * 1000 - 120)
            let drawStart = Date()
            draw(compositor, state, viewport, into: target)          // sharp frame
            panDrawMs.append(Date().timeIntervalSince(drawStart) * 1000)
            XCTAssertTrue(compositor.zoomSourceLock.withLock { compositor.zoomSource } === source, "pans reuse the one decode")
        }
        let peak = sampler.stop()

        // Zoom-out drops region and source.
        draw(compositor, state, .init(size: size, fitted: fitted), into: target)
        XCTAssertNil(compositor.sharpLock.withLock { compositor.sharpRegion })
        XCTAssertNil(compositor.zoomSourceLock.withLock { compositor.zoomSource })

        let avgRegion = panRegionMs.reduce(0, +) / Double(panRegionMs.count)
        let avgDraw = panDrawMs.reduce(0, +) / Double(panDrawMs.count)
        print(String(format: "ZOOM_MEMORY 48MP baseline %.0f MB peak %.0f MB (+%.0f MB); source %.0f×%.0f",
                     baseline, peak, peak - baseline, source.extent.width, source.extent.height))
        print(String(format: "ZOOM_PAN first region %.0f ms; pan region avg %.0f ms worst %.0f ms; pan draw avg %.1f ms worst %.1f ms",
                     firstMs, avgRegion, panRegionMs.max() ?? 0, avgDraw, panDrawMs.max() ?? 0))
        XCTAssertLessThan(peak - baseline, 200, "a full 48 MP decode alone would be ~186 MB")
    }
}

import CoreImage
import Metal
import QuartzCore
import XCTest
@testable import Lumo

/// The editor's Metal preview (`PreviewCompositor`): same pixels as the CGImage path (cached filter stage and
/// zoom included, upright, no colour shift), and draw timings (printed as `PREVIEW_TIMING`).
final class PreviewCompositorTests: XCTestCase {
    private let engine = RenderEngine.shared

    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    }

    private func makeCompositor() throws -> PreviewCompositor {
        let url = repoRoot.appendingPathComponent("local-filters/reference/original.jpg")
        guard FileManager.default.fileExists(atPath: url.path) else { throw XCTSkip("no original.jpg") }
        let photo = try XCTUnwrap(FilterPhoto(url: url))
        return try XCTUnwrap(PreviewCompositor(photo: photo, engine: engine))
    }

    /// An offscreen CAMetalLayer configured like the editor's MTKView: draws go to real drawables (same path).
    private func texture(_ size: CGSize, _ compositor: PreviewCompositor) throws -> CAMetalLayer {
        let layer = CAMetalLayer()
        layer.device = compositor.device
        layer.pixelFormat = .bgra8Unorm
        layer.framebufferOnly = false
        layer.colorspace = compositor.colorSpace
        layer.drawableSize = size
        return layer
    }

    /// Draws into a new drawable (not presented), waits for the GPU and returns its texture.
    @discardableResult
    private func draw(_ compositor: PreviewCompositor, _ state: EditState, original: Bool = false,
                      _ viewport: PreviewCompositor.Viewport, into layer: CAMetalLayer) -> MTLTexture? {
        guard let drawable = layer.nextDrawable() else {
            XCTFail("no drawable")
            return nil
        }
        let done = DispatchSemaphore(value: 0)
        XCTAssertTrue(compositor.draw(state, showOriginal: original, viewport: viewport, to: drawable, present: false) { done.signal() })
        done.wait()
        return drawable.texture
    }

    /// The texture's pixels (row 0 = top, as on screen) as a CIImage.
    private func readBack(_ texture: MTLTexture?, colorSpace: CGColorSpace) throws -> CIImage {
        let texture = try XCTUnwrap(texture)
        let w = texture.width, h = texture.height
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        texture.getBytes(&bytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        let provider = try XCTUnwrap(CGDataProvider(data: Data(bytes) as CFData))
        let image = try XCTUnwrap(CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                                          space: colorSpace, bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider,
                                          decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        return CIImage(cgImage: image)
    }

    /// The CGImage path's render of the same frame: the whole uncached graph on the 1600px working image, placed.
    private func reference(_ compositor: PreviewCompositor, _ state: EditState, original: Bool = false,
                           _ viewport: PreviewCompositor.Viewport) throws -> CIImage {
        let base = CIImage(cgImage: try XCTUnwrap(compositor.photo.image(maxSide: RenderEngine.previewSide)))
        let picture = original ? base : engine.image(for: state, input: base)
        let rect = viewport.imageRect
        let place = CGAffineTransform(translationX: rect.minX, y: rect.minY)
            .scaledBy(x: rect.width / base.extent.width, y: rect.height / base.extent.height)
        let bounds = CGRect(origin: .zero, size: viewport.size)
        let placed = picture.transformed(by: place, highQualityDownsample: true).cropped(to: bounds)
        let cg = try XCTUnwrap(engine.context.createCGImage(placed, from: bounds, format: .RGBA8, colorSpace: compositor.colorSpace))
        return CIImage(cgImage: cg)
    }

    private let edited = EditState(filterId: "coast", intensity: 0.9,
                                   adjustments: [.exposure: 20, .contrast: 30, .highlights: -40, .warmth: 25, .vignette: 40])

    /// Full working-image size (no resampling): live, cached filter stage and original all match the CGImage path.
    func testMetalPreviewMatchesCGImagePath() throws {
        let compositor = try makeCompositor()
        let size = compositor.photo.pixelSize.applying(.init(scaleX: RenderEngine.previewSide / compositor.photo.longSide,
                                                             y: RenderEngine.previewSide / compositor.photo.longSide))
        let full = CGSize(width: size.width.rounded(), height: size.height.rounded())
        let viewport = PreviewCompositor.Viewport(size: full, fitted: full)
        let target = try texture(full, compositor)

        for (label, state, original) in [("live", edited, false), ("cached", edited, false), ("cached+adjust", { var s = edited; s[.exposure] = 35; return s }(), false), ("original", edited, true)] {
            let back = try readBack(draw(compositor, state, original: original, viewport, into: target), colorSpace: compositor.colorSpace)
            let metal = Pixels(back, engine)
            let expected = Pixels(try reference(compositor, state, original: original, viewport), engine, size: metal.size)
            let de = metal.meanDeltaE(expected)
            print("PREVIEW_MATCH \(label) ΔE \(String(format: "%.3f", de))")
            XCTAssertLessThan(de, 0.6, "\(label): Metal preview vs CGImage path")
        }
    }

    /// 3× zoom, panned: only the visible region is drawn, and it matches the same crop of the full render.
    func testZoomedPreviewMatchesCrop() throws {
        let compositor = try makeCompositor()
        let viewport = PreviewCompositor.Viewport(size: CGSize(width: 900, height: 900), fitted: CGSize(width: 900, height: 600),
                                                  zoom: 3, offset: CGSize(width: 400, height: -300))
        let target = try texture(viewport.size, compositor)
        draw(compositor, edited, viewport, into: target)
        let drawn = draw(compositor, edited, viewport, into: target)   // cached filter stage
        let metal = Pixels(try readBack(drawn, colorSpace: compositor.colorSpace), engine)
        let expected = Pixels(try reference(compositor, edited, viewport), engine, size: metal.size)
        let de = metal.meanDeltaE(expected)
        print("PREVIEW_MATCH zoom3x ΔE \(String(format: "%.3f", de))")
        // 3× upscale: the uncached reference lets Core Image move the scale ahead of the colour steps, the
        // cached stage can't — edge pixels interpolate a little differently (≈ 0.6), not a colour shift.
        XCTAssertLessThan(de, 1.0)
    }

    /// Zoom 1 in a phone-sized canvas: the source is the fitted on-screen size (Lanczos from the working image).
    func testFittedPreviewMatches() throws {
        let compositor = try makeCompositor()
        let viewport = phoneViewport(compositor)
        XCTAssertLessThan(compositor.sourceSide(for: viewport), Int(RenderEngine.previewSide), "fitted source is smaller")
        let target = try texture(viewport.size, compositor)
        for label in ["live", "cached"] {
            let metal = Pixels(try readBack(draw(compositor, edited, viewport, into: target), colorSpace: compositor.colorSpace), engine)
            let expected = Pixels(try reference(compositor, edited, viewport), engine, size: metal.size)
            let de = metal.meanDeltaE(expected)
            print("PREVIEW_MATCH fitted-\(label) ΔE \(String(format: "%.3f", de))")
            XCTAssertLessThan(de, 1.0)
        }
    }

    // MARK: Sharp zoom

    /// Tone and colour at ~1/10 size: an area downscale (Lanczos), so fine detail averages out.
    private func toneAndColour(_ image: CIImage) -> Pixels {
        let scale = 111 / image.extent.width
        return Pixels(image.transformed(by: CGAffineTransform(scaleX: scale, y: scale), highQualityDownsample: true), engine)
    }

    /// A 12 MP (4000 × 3000) JPEG of fine random detail over colour gradients, in the temp directory.
    private func syntheticLargePhoto() throws -> PreviewCompositor {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sharp-zoom-12mp-v2.jpg")
        if !FileManager.default.fileExists(atPath: url.path) {
            let w = 4000, h = 3000
            var bytes = [UInt8](repeating: 255, count: w * h * 4)
            var seed: UInt32 = 12345
            for y in 0..<h {
                for x in 0..<w {
                    seed = seed &* 1_664_525 &+ 1_013_904_223
                    let noise = Int(seed >> 24) - 128   // ±128: pixel-level detail
                    let i = (y * w + x) * 4
                    bytes[i] = UInt8(clamping: 60 + x * 140 / w + noise / 5)
                    bytes[i + 1] = UInt8(clamping: 90 + y * 120 / h + noise / 5)
                    bytes[i + 2] = UInt8(clamping: 150 + noise / 5)
                }
            }
            let space = CGColorSpace(name: CGColorSpace.sRGB)!
            let context = try XCTUnwrap(CGContext(data: &bytes, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                                  space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            let image = try XCTUnwrap(context.makeImage())
            try engine.context.writeJPEGRepresentation(of: CIImage(cgImage: image), to: url, colorSpace: space,
                                                       options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.95])
        }
        let photo = try XCTUnwrap(FilterPhoto(url: url))
        XCTAssertEqual(photo.pixelSize, CGSize(width: 4000, height: 3000))
        return try XCTUnwrap(PreviewCompositor(photo: photo, engine: engine))
    }

    /// At 3×, the region decoded from the 12 MP original has more detail than the upscaled working image, with the
    /// same tone and colour (filter + adjustments with size-dependent effects).
    func testSharpZoomHasMoreDetailSameLook() async throws {
        let compositor = try syntheticLargePhoto()
        let state = EditState(filterId: "coast", intensity: 0.9,
                              adjustments: [.exposure: 15, .contrast: 20, .vignette: 40, .bloom: 30, .sharpen: 30])
        let viewport = phoneViewport(compositor, zoom: 3)
        XCTAssertTrue(compositor.needsSharp(viewport))
        let layer = try texture(viewport.size, compositor)

        let upscaled = Pixels(try readBack(draw(compositor, state, viewport, into: layer), colorSpace: compositor.colorSpace), engine)
        await compositor.waitForSharpRegion()
        let sharp = Pixels(try readBack(draw(compositor, state, viewport, into: layer), colorSpace: compositor.colorSpace), engine)
        print(String(format: "SHARP_ZOOM local variance upscaled %.4f sharp %.4f", upscaled.highPass, sharp.highPass))
        XCTAssertGreaterThan(sharp.highPass, upscaled.highPass * 1.5, "3× zoom from the original shows more detail")

        // Same look: tone and colour match the upscaled working-image render, untouched and edited.
        var deltas: [Double] = []
        for original in [true, false] {
            let a = toneAndColour(try readBack(draw(compositor, state, original: original, viewport, into: layer), colorSpace: compositor.colorSpace))
            deltas.append(a.meanDeltaE(toneAndColour(try reference(compositor, state, original: original, viewport))))
        }
        print(String(format: "SHARP_ZOOM synthetic ΔE untouched %.3f edited %.3f", deltas[0], deltas[1]))
        XCTAssertLessThan(deltas[0], 1.5, "untouched")
        XCTAssertLessThan(deltas[1], 1.5, "the filter + adjust chain looks the same on the sharp region")

        // Zooming out drops the region.
        draw(compositor, state, phoneViewport(compositor), into: layer)
        XCTAssertNil(compositor.sharpLock.withLock { compositor.sharpRegion })
    }

    /// A real photo (original.jpg, 6 MP) at 3×: the sharp frame has the same tone and colour as the upscaled one.
    func testSharpZoomMatchesOnRealPhoto() async throws {
        let compositor = try makeCompositor()
        let viewport = phoneViewport(compositor, zoom: 3)
        let layer = try texture(viewport.size, compositor)
        draw(compositor, edited, viewport, into: layer)
        await compositor.waitForSharpRegion()
        for original in [true, false] {
            let a = toneAndColour(try readBack(draw(compositor, edited, original: original, viewport, into: layer), colorSpace: compositor.colorSpace))
            let de = a.meanDeltaE(toneAndColour(try reference(compositor, edited, original: original, viewport)))
            print(String(format: "SHARP_ZOOM original.jpg %@ ΔE %.3f", original ? "untouched" : "edited", de))
            XCTAssertLessThan(de, 1.5)
        }
    }

    // MARK: Timing

    /// iPhone 17 photo area (~370 × 470 pt at 3×) with original.jpg fitted.
    private func phoneViewport(_ compositor: PreviewCompositor, zoom: CGFloat = 1) -> PreviewCompositor.Viewport {
        let size = CGSize(width: 1110, height: 1410)
        let aspect = compositor.photo.pixelSize.width / compositor.photo.pixelSize.height
        let fitted = size.width / size.height > aspect
            ? CGSize(width: size.height * aspect, height: size.height) : CGSize(width: size.width, height: size.width / aspect)
        return PreviewCompositor.Viewport(size: size, fitted: CGSize(width: fitted.width.rounded(), height: fitted.height.rounded()), zoom: zoom)
    }

    private func measure(_ compositor: PreviewCompositor, _ viewport: PreviewCompositor.Viewport, frames: Int = 30,
                         _ step: (Int) -> EditState) async throws -> PreviewCompositor.Stats {
        let target = try texture(viewport.size, compositor)
        draw(compositor, step(0), viewport, into: target)   // warm-up: decode, textures, kernels, sharp region
        await compositor.waitForSharpRegion()
        draw(compositor, step(0), viewport, into: target)
        draw(compositor, step(0), viewport, into: target)
        compositor.resetStats()
        for i in 1...frames { draw(compositor, step(i), viewport, into: target) }
        return compositor.lastStats
    }

    func testDrawTimings() async throws {
        let compositor = try makeCompositor()
        let adjustDrag = try await measure(compositor, phoneViewport(compositor)) { i in
            var s = edited; s[.exposure] = 20 + i; return s
        }
        let intensityDrag = try await measure(compositor, phoneViewport(compositor)) { i in
            EditState(filterId: "coast", intensity: 0.4 + Double(i) / 60, adjustments: edited.adjustments)
        }
        XCTAssertTrue(compositor.needsSharp(phoneViewport(compositor, zoom: 3)), "original.jpg (6 MP) zooms sharp")
        let zoomed = try await measure(compositor, phoneViewport(compositor, zoom: 3)) { i in
            var s = edited; s[.exposure] = 20 + i; return s
        }
        // Step 6 path for comparison: CGImage render at the 1080px drag size.
        _ = await engine.preview(for: edited, photo: compositor.photo, maxSide: 1080)
        engine.resetPreviewAverage()
        for i in 0..<10 {
            var s = edited; s[.exposure] = 20 + i
            _ = await engine.preview(for: s, photo: compositor.photo, maxSide: 1080)
        }
        let old = engine.lastTimings.previewAverageMs ?? 0

        func row(_ name: String, _ s: PreviewCompositor.Stats) -> String {
            String(format: "%@ avg %.1f worst %.1f", name, s.averageMs ?? -1, s.worstMs ?? -1)
        }
        print("PREVIEW_TIMING " + [row("adjustDrag", adjustDrag), row("intensityDrag", intensityDrag), row("zoom3x", zoomed),
                                   String(format: "step6CGImage1080 avg %.1f", old)].joined(separator: " | "))
        for stats in [adjustDrag, intensityDrag, zoomed] {
            XCTAssertLessThan(try XCTUnwrap(stats.averageMs), 120, "simulator preview draw budget")
        }
    }
}

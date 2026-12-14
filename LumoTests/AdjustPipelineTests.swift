import CoreImage
import XCTest
@testable import Lumo

/// Adjust tool rendering: identity at 0, direction of every tool, chain shape/order, preview ≈ export, timing.
/// Uses local-filters/reference/original.jpg (3024×2016) when present.
final class AdjustPipelineTests: XCTestCase {
    private let engine = RenderEngine.shared

    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    }

    private func originalURL() throws -> URL {
        let url = repoRoot.appendingPathComponent("local-filters/reference/original.jpg")
        guard FileManager.default.fileExists(atPath: url.path) else { throw XCTSkip("no original.jpg") }
        return url
    }

    private func originalPhoto() throws -> FilterPhoto { try XCTUnwrap(FilterPhoto(url: originalURL())) }

    /// original.jpg at `maxSide`, upright, as Core Image input.
    private func input(maxSide: CGFloat = 800) throws -> CIImage {
        CIImage(cgImage: try XCTUnwrap(originalPhoto().image(maxSide: maxSide)))
    }

    private func state(_ values: [AdjustTool: Int], filter: String? = nil, intensity: Double = 0) -> EditState {
        EditState(filterId: filter, intensity: intensity, adjustments: values)
    }

    // MARK: Identity / shape

    func testEveryToolAtZeroIsIdentity() throws {
        let image = try input()
        let reference = Pixels(image, engine)
        for tool in AdjustTool.allCases {
            var s = EditState.original
            s[tool] = 40
            s[tool] = 0
            XCTAssertTrue(AdjustPipeline.stages(for: s, extent: image.extent).isEmpty, "\(tool) at 0 adds a stage")
            let out = Pixels(AdjustPipeline.apply(s, to: image), engine)
            XCTAssertLessThan(out.meanDeltaE(reference), 0.5, "\(tool) at 0")
        }
    }

    func testWarmthAndTintAreOneTemperatureAndTint() throws {
        let stages = AdjustPipeline.stages(for: state([.warmth: 50, .tint: -30]), extent: CGRect(x: 0, y: 0, width: 800, height: 600))
        XCTAssertEqual(stages.map(\.name), ["temperatureAndTint"])
    }

    func testRenderingOrder() {
        var all = EditState.original
        AdjustTool.allCases.forEach { all[$0] = 50 }
        let names = AdjustPipeline.stages(for: all, extent: CGRect(x: 0, y: 0, width: 800, height: 600)).map(\.name)
        XCTAssertEqual(names, AdjustPipeline.renderOrder)
        XCTAssertEqual(names, ["exposure", "brightness", "contrast", "highlightsShadows", "brilliance", "blackPoint",
                               "saturation", "vibrance", "temperatureAndTint", "sharpen", "bloom", "vignette", "grain"])
    }

    /// The filter renders before the adjustments: exposure on top of a B&W filter stays grey.
    func testFilterRendersBeforeAdjustments() throws {
        let image = try input(maxSide: 400)
        let out = Pixels(engine.image(for: state([.exposure: 40], filter: "mono", intensity: 1), input: image), engine)
        XCTAssertLessThan(out.meanChroma, 3, "adjustments come after the filter")
        XCTAssertGreaterThan(out.meanLuma, Pixels(engine.image(for: state([:], filter: "mono", intensity: 1), input: image), engine).meanLuma)
    }

    // MARK: Directions at ±100

    private func render(_ values: [AdjustTool: Int], _ image: CIImage) -> Pixels {
        Pixels(AdjustPipeline.apply(state(values), to: image), engine)
    }

    func testDirections() throws {
        let image = try input()
        let o = Pixels(image, engine)
        XCTAssertGreaterThan(render([.exposure: 100], image).meanLuma, o.meanLuma + 0.1)
        XCTAssertLessThan(render([.exposure: -100], image).meanLuma, o.meanLuma - 0.1)
        XCTAssertGreaterThan(render([.brightness: 100], image).meanLuma, o.meanLuma + 0.05)
        XCTAssertLessThan(render([.brightness: -100], image).meanLuma, o.meanLuma - 0.05)
        XCTAssertGreaterThan(render([.contrast: 100], image).lumaStdDev, o.lumaStdDev)
        XCTAssertLessThan(render([.contrast: -100], image).lumaStdDev, o.lumaStdDev)
        XCTAssertLessThan(render([.highlights: -100], image).meanLuma(where: { $0 > 0.7 }, reference: o), o.meanLuma(where: { $0 > 0.7 }, reference: o))
        XCTAssertGreaterThan(render([.shadows: 100], image).meanLuma(where: { $0 < 0.3 }, reference: o), o.meanLuma(where: { $0 < 0.3 }, reference: o))
        XCTAssertLessThan(render([.blackPoint: 100], image).meanLuma(where: { $0 < 0.3 }, reference: o), o.meanLuma(where: { $0 < 0.3 }, reference: o))
        XCTAssertGreaterThan(render([.blackPoint: -100], image).meanLuma(where: { $0 < 0.3 }, reference: o), o.meanLuma(where: { $0 < 0.3 }, reference: o))
        XCTAssertGreaterThan(render([.brilliance: 100], image).meanLuma(where: { $0 < 0.3 }, reference: o), o.meanLuma(where: { $0 < 0.3 }, reference: o))
        XCTAssertGreaterThan(render([.warmth: 100], image).redOverBlue, o.redOverBlue * 1.08)
        XCTAssertLessThan(render([.warmth: -100], image).redOverBlue, o.redOverBlue * 0.92)
        XCTAssertGreaterThan(render([.tint: 100], image).magentaOverGreen, o.magentaOverGreen + 0.02)
        XCTAssertLessThan(render([.tint: -100], image).magentaOverGreen, o.magentaOverGreen - 0.02)
        XCTAssertLessThan(render([.saturation: -100], image).meanChroma, 1.5, "near-grey")
        XCTAssertGreaterThan(render([.saturation: 100], image).meanChroma, o.meanChroma * 1.3)
        XCTAssertGreaterThan(render([.vibrance: 100], image).meanChroma, o.meanChroma * 1.05)
        XCTAssertLessThan(render([.vibrance: -100], image).meanChroma, o.meanChroma * 0.95)
        XCTAssertGreaterThan(render([.sharpen: 100], image).highPass, o.highPass * 1.1)
        XCTAssertGreaterThan(render([.bloom: 100], image).meanLuma, o.meanLuma + 0.01)
        XCTAssertGreaterThan(render([.grain: 100], image).highPass, o.highPass * 1.1, "grain raises local variance")

        let v = render([.vignette: 100], image)
        let cornerDrop = o.cornerLuma - v.cornerLuma, centreDrop = o.centreLuma - v.centreLuma
        XCTAssertGreaterThan(cornerDrop, 0.05)
        XCTAssertGreaterThan(cornerDrop, centreDrop * 3, "corners darken more than the centre")
    }

    // MARK: Preview ≈ export

    private func assertPreviewMatchesExport(_ s: EditState, maxDeltaE: Double, file: StaticString = #filePath, line: UInt = #line) async throws {
        let photo = try originalPhoto()
        let rendered = await engine.preview(for: s, photo: photo)
        let preview = try XCTUnwrap(rendered)
        let result = try await engine.export(original: photo, state: s)
        defer { try? FileManager.default.removeItem(at: result.url) }
        XCTAssertGreaterThan(result.pixelSize.width, CGFloat(preview.width) * 1.5, "export is larger than the preview", file: file, line: line)
        let export = try XCTUnwrap(CIImage(contentsOf: result.url))
        // Both at 400px: compares tone and colour, not the two resampling paths (ImageIO preview decode vs.
        // Lanczos) on fine grass/leaf detail, which alone differ by ΔE ≈ 1.1 at 1600px with no edit at all.
        let side: CGFloat = 400
        func small(_ image: CIImage) -> CIImage {
            image.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: side / image.extent.width, kCIInputAspectRatioKey: 1])
        }
        let a = Pixels(small(CIImage(cgImage: preview)), engine)
        let b = Pixels(small(export), engine, size: a.size)
        let de = a.meanDeltaE(b)
        XCTAssertLessThan(de, maxDeltaE, "preview vs downscaled export ΔE \(de)", file: file, line: line)
    }

    func testPreviewMatchesExportWithoutGrain() async throws {
        let first = try XCTUnwrap(FilterCatalog.shared.filters.first)
        try await assertPreviewMatchesExport(state([.exposure: 30, .contrast: 25, .highlights: -40, .shadows: 30, .saturation: 20,
                                                    .warmth: 20, .tint: -10, .blackPoint: 15], filter: first.id, intensity: 0.8),
                                             maxDeltaE: 1.5)
    }

    func testPreviewMatchesExportWithSizeDependentTools() async throws {
        try await assertPreviewMatchesExport(state([.sharpen: 60, .bloom: 50, .vignette: 60, .brilliance: 60]), maxDeltaE: 1.5)
    }
}

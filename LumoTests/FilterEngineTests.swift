import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import UIKit
import UniformTypeIdentifiers
import XCTest
@testable import Lumo

final class FilterEngineTests: XCTestCase {
    private let engine = RenderEngine.shared
    private let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

    // MARK: Helpers

    /// 96×64 test card: hue/brightness ramps plus a skin-tone patch and pure white/black.
    private func testImage() -> CIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 96, height: 64), format: format).image { context in
            for x in 0..<96 {
                for y in 0..<48 {
                    UIColor(hue: CGFloat(x) / 96, saturation: CGFloat(y) / 48, brightness: 0.35 + CGFloat(x % 7) / 10, alpha: 1).setFill()
                    context.fill(CGRect(x: x, y: y, width: 1, height: 1))
                }
            }
            UIColor(red: 0.85, green: 0.65, blue: 0.53, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 48, width: 32, height: 16))
            UIColor.white.setFill()
            context.fill(CGRect(x: 32, y: 48, width: 32, height: 16))
            UIColor.black.setFill()
            context.fill(CGRect(x: 64, y: 48, width: 32, height: 16))
        }
        return CIImage(cgImage: image.cgImage!)
    }

    private func pixels(_ image: CIImage) -> [UInt8] {
        let extent = image.extent.integral
        var buffer = [UInt8](repeating: 0, count: Int(extent.width * extent.height) * 4)
        engine.context.render(image, toBitmap: &buffer, rowBytes: Int(extent.width) * 4, bounds: extent,
                              format: .RGBA8, colorSpace: sRGB)
        return buffer
    }

    private func maxDifference(_ a: CIImage, _ b: CIImage) -> Int {
        zip(pixels(a), pixels(b)).map { abs(Int($0) - Int($1)) }.max() ?? 0
    }

    /// 512×512 identity LUT PNG (tile = blue, x = red, y = green) written to a temp file.
    private func identityLUTFile() throws -> URL {
        let side = 512
        var bytes = [UInt8](repeating: 255, count: side * side * 4)
        for b in 0..<64 {
            for g in 0..<64 {
                for r in 0..<64 {
                    let x = (b % 8) * 64 + r, y = (b / 8) * 64 + g
                    let p = (y * side + x) * 4
                    bytes[p] = UInt8((Double(r) * 255 / 63).rounded())
                    bytes[p + 1] = UInt8((Double(g) * 255 / 63).rounded())
                    bytes[p + 2] = UInt8((Double(b) * 255 / 63).rounded())
                }
            }
        }
        let provider = try XCTUnwrap(CGDataProvider(data: Data(bytes) as CFData))
        let image = try XCTUnwrap(CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4,
                                          space: sRGB, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                          provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("identity-\(UUID().uuidString).png")
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return url
    }

    private func plainFilter(lut: String = "test.png") -> FilterDefinition {
        FilterDefinition(id: "test", name: "Test", categories: ["Popular"], lut: lut, defaultIntensity: 1, effects: .none)
    }

    // MARK: LUT

    func testIdentityLUTLeavesImageUnchanged() throws {
        let cube = try LUTCache.load(url: identityLUTFile())
        XCTAssertEqual(cube.dimension, 64)
        XCTAssertEqual(cube.data.count, 64 * 64 * 64 * 4 * MemoryLayout<Float>.size)

        let input = testImage()
        let output = FilterPipeline.apply(EditState(filterId: "test", intensity: 1), to: input, filter: plainFilter(), cube: cube)
        XCTAssertLessThanOrEqual(maxDifference(input, output), 1, "identity LUT changes the image by more than 1/255")
    }

    func testIntensityZeroIsInputAndOneIsFullLUT() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "mono", withExtension: "png"))
        let cube = try LUTCache.load(url: url)
        let input = testImage()
        let filter = plainFilter()

        let none = FilterPipeline.apply(EditState(filterId: "test", intensity: 0), to: input, filter: filter, cube: cube)
        XCTAssertEqual(maxDifference(input, none), 0)

        let lut = CIFilter.colorCubeWithColorSpace()
        lut.inputImage = input
        lut.cubeDimension = 64
        lut.cubeData = cube.data
        lut.colorSpace = sRGB
        let expected = try XCTUnwrap(lut.outputImage)
        let full = FilterPipeline.apply(EditState(filterId: "test", intensity: 1), to: input, filter: filter, cube: cube)
        XCTAssertLessThanOrEqual(maxDifference(expected, full), 1)
        XCTAssertGreaterThan(maxDifference(input, full), 10, "the cine LUT visibly changes the image")

        let half = FilterPipeline.apply(EditState(filterId: "test", intensity: 0.5), to: input, filter: filter, cube: cube)
        let a = pixels(input), b = pixels(expected), m = pixels(half)
        var worstMidpoint = 0, outside = 0
        for i in 0..<a.count {
            let lo = Int(min(a[i], b[i])), hi = Int(max(a[i], b[i])), value = Int(m[i])
            if value < lo - 1 || value > hi + 1 { outside += 1 }
            worstMidpoint = max(worstMidpoint, abs((lo + hi) / 2 - value))
        }
        // The mix is a + (b − a) × t on sRGB-encoded values, so 0.5 is the sRGB midpoint.
        XCTAssertEqual(outside, 0, "intensity 0.5 sits between input and full LUT output")
        XCTAssertLessThanOrEqual(worstMidpoint, 2, "intensity 0.5 is halfway (sRGB)")
    }

    func testMalformedLUTFailsGracefully() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let small = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64), format: format).image { _ in }
        XCTAssertThrowsError(try LUTCache.cube(from: small.cgImage!)) { error in
            XCTAssertEqual(error as? LUTError, .wrongSize(width: 64, height: 64))
        }
        XCTAssertNil(LUTCache(bundle: .main).cube(named: "does-not-exist.png"))
    }

    func testLUTCacheEvictsLeastRecentlyUsed() {
        let cache = LUTCache(bundle: .main, capacity: 2)
        let ids = FilterCatalog.shared.filters.prefix(3).map(\.lut)
        ids.forEach { XCTAssertNotNil(cache.cube(named: $0)) }
        XCTAssertEqual(cache.count, 2)
    }

    // MARK: Export

    /// A 5000×3000 (15 MP) JPEG with GPS metadata.
    private func largePhotoWithGPS() throws -> URL {
        let size = CGSize(width: 5000, height: 3000)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.systemOrange.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 2500, height: 3000))
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("large-\(UUID().uuidString).jpg")
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        let properties: [CFString: Any] = [
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 48.85, kCGImagePropertyGPSLongitude: 2.35],
        ]
        CGImageDestinationAddImage(destination, try XCTUnwrap(image.cgImage), properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return url
    }

    func testExportCapsAt12MPKeepsAspectAndDropsGPS() async throws {
        let photo = try XCTUnwrap(FilterPhoto(url: largePhotoWithGPS()))
        XCTAssertEqual(photo.pixelSize, CGSize(width: 5000, height: 3000))

        let result = try await engine.export(original: photo, state: EditState(filterId: "glow", intensity: 1))
        defer { try? FileManager.default.removeItem(at: result.url) }

        let source = try XCTUnwrap(CGImageSourceCreateWithURL(result.url as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetType(source) as String?, UTType.jpeg.identifier)
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        let width = try XCTUnwrap(properties[kCGImagePropertyPixelWidth] as? Double)
        let height = try XCTUnwrap(properties[kCGImagePropertyPixelHeight] as? Double)
        XCTAssertLessThanOrEqual(width * height, 12_000_000)
        XCTAssertGreaterThan(width * height, 11_800_000, "close to the cap, not far below")
        XCTAssertEqual(width / height, 5000.0 / 3000.0, accuracy: 0.003)
        XCTAssertNil(properties[kCGImagePropertyGPSDictionary], "no GPS")
        XCTAssertEqual(result.pixelSize, CGSize(width: width, height: height))
    }

    func testExportLongSideNeverUpscales() {
        XCTAssertEqual(RenderEngine.exportLongSide(for: CGSize(width: 3000, height: 4000)), 4000)   // 12 MP exactly
        XCTAssertEqual(RenderEngine.exportLongSide(for: CGSize(width: 800, height: 600)), 800)
        let side = RenderEngine.exportLongSide(for: CGSize(width: 6000, height: 8000))
        XCTAssertLessThanOrEqual(side * (side * 0.75).rounded(), 12_000_000)
    }

    // MARK: Grain

    /// Mean squared difference of horizontal neighbours relative to the variance: ≈ 1/(grain cell size).
    private func roughness(_ image: CIImage, crop: CGRect) -> Double {
        let values = pixels(image.cropped(to: crop)).enumerated().filter { $0.offset % 4 == 0 }.map { Double($0.element) }
        let width = Int(crop.width)
        let mean = values.reduce(0, +) / Double(values.count)
        let variance = values.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(values.count)
        var diff = 0.0, n = 0.0
        for i in values.indices where (i + 1) % width != 0 {
            diff += (values[i + 1] - values[i]) * (values[i + 1] - values[i])
            n += 1
        }
        return diff / n / (2 * variance)
    }

    func testGrainScalesWithImageSize() {
        let preview = CGRect(x: 0, y: 0, width: 1600, height: 1200)
        let export = CGRect(x: 0, y: 0, width: 4000, height: 3000)
        let previewGrain = FilterPipeline.grainLayer(extent: preview, amount: 1, size: 1)
        let exportGrain = FilterPipeline.grainLayer(extent: export, amount: 1, size: 1)

        // Same fraction of each image (10% of the width), so the grain should look the same size relative to it.
        let previewRough = roughness(previewGrain, crop: CGRect(x: 600, y: 500, width: 160, height: 160))
        let exportRough = roughness(exportGrain, crop: CGRect(x: 1500, y: 1250, width: 400, height: 400))
        // Rescale the export's per-pixel roughness to preview pixels (2.5× more pixels per grain cell).
        let normalized = exportRough * 2.5
        print("grain roughness: preview \(previewRough), export \(exportRough), export normalised \(normalized)")
        XCTAssertGreaterThan(exportRough, 0.01)
        XCTAssertEqual(normalized / previewRough, 1, accuracy: 0.35, "grain frequency relative to the image differs")

        // And the cell size itself follows the long side.
        XCTAssertEqual(FilterPipeline.grainCellSize(longSide: 4000, size: 1) / FilterPipeline.grainCellSize(longSide: 1600, size: 1), 2.5, accuracy: 0.001)
    }
}

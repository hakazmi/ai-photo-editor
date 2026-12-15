import ImageIO
import UIKit
import UniformTypeIdentifiers
import XCTest
@testable import Lumo

// MARK: - Credits

@MainActor
final class CreditStoreTests: XCTestCase {
    func testSpendAndRefund() throws {
        let credits = CreditStore(defaults: nil, purchased: 12)
        let spent = try credits.spend(1)
        XCTAssertEqual(credits.balance, 11)
        credits.refund(spent)
        XCTAssertEqual(credits.balance, 12)
    }

    func testInsufficientBalanceThrowsAndKeepsBalance() {
        let credits = CreditStore(defaults: nil, purchased: 1)
        XCTAssertThrowsError(try credits.spend(2)) { XCTAssertEqual($0 as? CreditError, .insufficient) }
        XCTAssertEqual(credits.balance, 1)
        XCTAssertNoThrow(try credits.spend(1))
        XCTAssertFalse(credits.canAfford)
        XCTAssertThrowsError(try credits.spend(1))
        XCTAssertEqual(credits.balance, 0)
    }
}

// MARK: - Poll interval

@MainActor
final class PollIntervalTests: XCTestCase {
    func testPollScheduleIs2sFor20sThen4sAndStopsAfter3Minutes() {
        XCTAssertEqual(JobStore.defaultPollInterval(age: 0), 2)
        XCTAssertEqual(JobStore.defaultPollInterval(age: 19.9), 2)
        XCTAssertEqual(JobStore.defaultPollInterval(age: 20), 4)
        XCTAssertEqual(JobStore.defaultPollInterval(age: 179), 4)
        XCTAssertNil(JobStore.defaultPollInterval(age: 180), "3 minutes: stop, the job stays pending")
        // Simulated schedule: ~10 checks in the first 20s, then every 4s until 3 minutes.
        var age: TimeInterval = 0, checks = 0
        while let next = JobStore.defaultPollInterval(age: age) { age += next; checks += 1 }
        XCTAssertEqual(checks, 10 + 40)
        XCTAssertEqual(age, 180)
    }
}

// MARK: - Image preparation

final class PhotoPreparationTests: XCTestCase {
    /// A 3000×2000 JPEG with GPS + EXIF metadata, rotated (EXIF orientation 6 = 90° clockwise).
    private func jpegWithMetadata() throws -> Data {
        let size = CGSize(width: 3000, height: 2000)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        let properties: [CFString: Any] = [
            kCGImagePropertyOrientation: 6,
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 51.5, kCGImagePropertyGPSLongitude: 0.12],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: "secret"],
        ]
        CGImageDestinationAddImage(destination, try XCTUnwrap(image.cgImage), properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    func testPrepareResizesEncodesJPEGAndStripsMetadata() throws {
        let original = try jpegWithMetadata()
        let source = try XCTUnwrap(CGImageSourceCreateWithData(original as CFData, nil))
        let input = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertNotNil(input[kCGImagePropertyGPSDictionary], "fixture has GPS")

        let loaded = try XCTUnwrap(PhotoPreparation.loadImage(data: original, maxPixel: 4000))
        let prepared = try XCTUnwrap(PhotoPreparation.prepare(loaded))

        let output = try XCTUnwrap(CGImageSourceCreateWithData(prepared.data as CFData, nil))
        XCTAssertEqual(CGImageSourceGetType(output) as String?, UTType.jpeg.identifier)
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(output, 0, nil) as? [CFString: Any])
        let width = try XCTUnwrap(properties[kCGImagePropertyPixelWidth] as? Int)
        let height = try XCTUnwrap(properties[kCGImagePropertyPixelHeight] as? Int)
        XCTAssertEqual(max(width, height), 2048, "long side capped at 2048px")
        XCTAssertGreaterThan(height, width, "orientation applied: the rotated photo is portrait")
        XCTAssertNil(properties[kCGImagePropertyGPSDictionary], "no GPS")
        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
        XCTAssertNil(exif?[kCGImagePropertyExifUserComment], "no EXIF user data")
        let orientation = properties[kCGImagePropertyOrientation] as? Int
        XCTAssertTrue(orientation == nil || orientation == 1, "pixels are upright")
    }

    func testSmallPhotosAreNotUpscaled() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let small = UIGraphicsImageRenderer(size: CGSize(width: 800, height: 600), format: format).image { _ in }
        let prepared = try XCTUnwrap(PhotoPreparation.prepare(small))
        let output = try XCTUnwrap(CGImageSourceCreateWithData(prepared.data as CFData, nil))
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(output, 0, nil) as? [CFString: Any])
        XCTAssertEqual(properties[kCGImagePropertyPixelWidth] as? Int, 800)
    }
}

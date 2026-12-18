import XCTest
import UIKit
@testable import Lumo

/// Creations thumbnails: decoded once per path + size, dropped when the creation's folder goes.
final class ThumbnailCacheTests: XCTestCase {
    private var root: URL!
    private var files: CreationFiles!

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ThumbCache-\(UUID())/Creations")
        files = CreationFiles(root: root)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root.deletingLastPathComponent())
        super.tearDown()
    }

    private func writeJPEG(id: UUID) throws -> String {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 800, height: 1000)).image { ctx in
            UIColor.orange.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 800, height: 1000))
        }
        return try files.writeOriginal(try XCTUnwrap(image.jpegData(compressionQuality: 0.9)), id: id, base: "after")
    }

    func testSecondLoadComesFromCache() async throws {
        let cache = ThumbnailCache()
        let url = try XCTUnwrap(files.url(try writeJPEG(id: UUID())))
        let first = await cache.load(url, maxPixel: 240)
        XCTAssertNotNil(first)
        XCTAssertLessThanOrEqual(max(first!.size.width, first!.size.height) * first!.scale, 240)
        // Gone from disk: only the cache can still answer.
        try FileManager.default.removeItem(at: url)
        let second = await cache.load(url, maxPixel: 240)
        XCTAssertTrue(first === second, "the decoded image is reused")
    }

    func testSizeIsPartOfTheKey() async throws {
        let cache = ThumbnailCache()
        let url = try XCTUnwrap(files.url(try writeJPEG(id: UUID())))
        let small = await cache.load(url, maxPixel: 120)
        let large = await cache.load(url, maxPixel: 240)
        XCTAssertFalse(small === large)
        XCTAssertNotNil(cache.image(for: url, maxPixel: 120))
        XCTAssertNotNil(cache.image(for: url, maxPixel: 240))
    }

    func testRemoveFolderDropsOnlyThatCreation() async throws {
        let cache = ThumbnailCache()
        let a = UUID(), b = UUID()
        let urlA = try XCTUnwrap(files.url(try writeJPEG(id: a)))
        let urlB = try XCTUnwrap(files.url(try writeJPEG(id: b)))
        _ = await cache.load(urlA, maxPixel: 240)
        _ = await cache.load(urlB, maxPixel: 240)
        cache.removeFolder(files.folder(a))
        XCTAssertNil(cache.image(for: urlA, maxPixel: 240))
        XCTAssertNotNil(cache.image(for: urlB, maxPixel: 240))
    }

    func testDeletingOrTrashingACreationClearsTheSharedCache() async throws {
        let shared = ThumbnailCache.shared
        let removed = UUID(), trashed = UUID()
        let urlRemoved = try XCTUnwrap(files.url(try writeJPEG(id: removed)))
        let urlTrashed = try XCTUnwrap(files.url(try writeJPEG(id: trashed)))
        _ = await shared.load(urlRemoved, maxPixel: 240)
        _ = await shared.load(urlTrashed, maxPixel: 240)
        XCTAssertNotNil(shared.image(for: urlRemoved, maxPixel: 240))

        files.removeFolder(removed)              // Clear all / launch clean-up
        _ = files.moveToTrash(trashed)           // swipe delete (Undo window)
        XCTAssertNil(shared.image(for: urlRemoved, maxPixel: 240))
        XCTAssertNil(shared.image(for: urlTrashed, maxPixel: 240))
    }

    func testMissingFileIsNotCached() async {
        let cache = ThumbnailCache()
        let url = root.appendingPathComponent("\(UUID())/after.jpg")
        let image = await cache.load(url, maxPixel: 240)
        XCTAssertNil(image)
        XCTAssertNil(cache.image(for: url, maxPixel: 240))
    }
}

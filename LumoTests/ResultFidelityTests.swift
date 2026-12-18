import ImageIO
import UIKit
import UniformTypeIdentifiers
import XCTest
@testable import Lumo

/// B7: results are stored, saved to Photos and shared as the server's original bytes (no re-encode); the before
/// photo is the prepared upload's exact bytes; uploads are JPEG 0.92.
@MainActor
final class ResultFidelityTests: XCTestCase {
    private var files: CreationFiles!

    override func setUp() async throws {
        files = CreationFiles(root: FileManager.default.temporaryDirectory
            .appendingPathComponent("Fidelity-\(UUID().uuidString)/Creations"))
    }

    private func encoded(_ type: UTType, width: Int = 96, height: Int = 128, quality: CGFloat = 0.97) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { ctx in
            UIColor.systemTeal.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
            UIColor.systemPink.setFill(); ctx.fill(CGRect(x: 10, y: 10, width: 30, height: 40))
        }.cgImage!
        let data = NSMutableData()
        let dest = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return data as Data
    }

    private func store(_ data: Data) -> JobStore {
        let downloads: JobStore.Downloader = { _ in data }
        return JobStore(container: CreationStore.makeContainer(inMemory: true), files: files,
                        credits: CreditStore(defaults: nil, purchased: 5), service: ScriptedService([.queued]),
                        download: downloads, defaults: nil)
    }

    func testDownloadedJPEGResultIsStoredByteForByte() async throws {
        let original = encoded(.jpeg)
        let jobs = store(original)
        let id = jobs.insertForDebug(lookId: "night-flash", gender: .women, status: .ready, before: nil, after: nil, jobId: "j")
        jobs.creation(id)?.resultURL = "https://r.example/a.jpg"
        await jobs.downloadResult(id)
        let path = try XCTUnwrap(jobs.creation(id)?.afterPath)
        XCTAssertTrue(path.hasSuffix("/after.jpg"))
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(files.url(path))), original, "no re-encode")
    }

    func testDownloadedPNGResultStaysPNG() async throws {
        let original = encoded(.png)
        let jobs = store(original)
        let id = jobs.insertForDebug(lookId: "night-flash", gender: .women, status: .ready, before: nil, after: nil, jobId: "j")
        jobs.creation(id)?.resultURL = "https://r.example/a.png"
        await jobs.downloadResult(id)
        let path = try XCTUnwrap(jobs.creation(id)?.afterPath)
        XCTAssertTrue(path.hasSuffix("/after.png"), path)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(files.url(path))), original)
    }

    func testBeforePhotoIsTheExactUploadBytes() throws {
        let upload = encoded(.jpeg, quality: 0.92)
        let jobs = store(upload)
        let id = try jobs.start(lookId: "night-flash", gender: .women, imageData: upload)
        let path = try XCTUnwrap(jobs.creation(id)?.beforePath)
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(files.url(path))), upload)
    }

    func testWriteOriginalRefusesNonImages() {
        XCTAssertThrowsError(try files.writeOriginal(Data("not an image".utf8), id: UUID(), base: "after"))
        XCTAssertNil(CreationFiles.imageExtension(Data([0xFF, 0xD8, 0xFF])), "a truncated JPEG doesn't count")
    }

    func testSaveToPhotosUsesTheOriginalFileOrHEIC095() throws {
        let id = UUID()
        for type in [UTType.jpeg, .png, .heic] {
            let path = try files.writeOriginal(encoded(type), id: id, base: "r-\(type.preferredFilenameExtension!)")
            let url = try XCTUnwrap(files.url(path))
            XCTAssertEqual(PhotoSaver.photosFile(for: url), url, "\(type): saved as it is")
        }
        let tiffPath = try files.writeOriginal(encoded(.tiff), id: id, base: "r-tiff")
        let heic = try XCTUnwrap(PhotoSaver.photosFile(for: XCTUnwrap(files.url(tiffPath))))
        XCTAssertEqual(heic.pathExtension, "heic", "another format: converted once")
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(heic as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetType(source) as String?, UTType.heic.identifier)
        XCTAssertEqual(PhotoSaver.heicQuality, 0.95)
    }

    func testUploadIsJPEG092() {
        XCTAssertEqual(PhotoPreparation.jpegQuality, 0.92)
    }
}

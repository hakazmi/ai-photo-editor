import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// Files of creations: `<root>/<id>/before.jpg` (the prepared upload's exact bytes: JPEG 0.92, no metadata) and the
/// result `after.<jpg|png|heic>` (the server's bytes, NEVER re-encoded; see `writeOriginal`).
/// The root (Application Support/Creations) is excluded from iCloud backup. Records store paths relative to it.
/// Deleted folders wait in a trash folder until their Undo window ends. Missing files are never an error.
struct CreationFiles: Sendable {
    static let jpegQuality: CGFloat = 0.9
    static let beforeName = "before.jpg"
    static let afterName = "after.jpg"
    /// Base name of the result; the extension comes from the bytes (`writeOriginal`).
    static let afterBase = "after"

    let root: URL
    let trash: URL

    init(root: URL) {
        self.root = root
        trash = root.deletingLastPathComponent().appendingPathComponent(root.lastPathComponent + "-Trash", isDirectory: true)
        let fm = FileManager.default
        try? fm.createDirectory(at: root, withIntermediateDirectories: true)
        try? fm.createDirectory(at: trash, withIntermediateDirectories: true)
        for var url in [root, trash] {
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? url.setResourceValues(values)
        }
    }

    /// Application Support/Creations.
    static var appDefault: CreationFiles {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return CreationFiles(root: support.appendingPathComponent("Creations", isDirectory: true))
    }

    func folder(_ id: UUID) -> URL {
        root.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    /// Absolute URL of a stored relative path (nil for nil).
    func url(_ relative: String?) -> URL? {
        relative.map { root.appendingPathComponent($0) }
    }

    func exists(_ relative: String?) -> Bool {
        url(relative).map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    }

    /// Re-encodes `image` as JPEG 0.9 without metadata into `<id>/<name>`; returns the relative path.
    @discardableResult
    func write(_ image: CGImage, id: UUID, name: String) throws -> String {
        guard let data = PhotoPreparation.encodeJPEG(image, quality: Self.jpegQuality) else { throw CocoaError(.fileWriteUnknown) }
        try FileManager.default.createDirectory(at: folder(id), withIntermediateDirectories: true)
        let relative = "\(id.uuidString)/\(name)"
        try data.write(to: root.appendingPathComponent(relative), options: .atomic)
        return relative
    }

    /// Writes `data` exactly as given (no decode → encode), after checking it decodes as an image. The file name is
    /// `<base>.<jpg|png|heic|…>` from the image type. Throws `CocoaError(.fileReadCorruptFile)` for non-images.
    @discardableResult
    func writeOriginal(_ data: Data, id: UUID, base: String) throws -> String {
        guard let ext = Self.imageExtension(data) else { throw CocoaError(.fileReadCorruptFile) }
        try FileManager.default.createDirectory(at: folder(id), withIntermediateDirectories: true)
        let relative = "\(id.uuidString)/\(base).\(ext)"
        try data.write(to: root.appendingPathComponent(relative), options: .atomic)
        return relative
    }

    /// The file extension for image bytes that decode (nil when they don't).
    static func imageExtension(_ data: Data) -> String? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0,
              CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                              kCGImageSourceThumbnailMaxPixelSize: 64] as CFDictionary) != nil,
              let type = CGImageSourceGetType(source).flatMap({ UTType($0 as String) })
        else { return nil }
        if type.conforms(to: .jpeg) { return "jpg" }
        return type.preferredFilenameExtension ?? "img"
    }

    /// Decodes any image data (upright, ≤ `maxPixel`) and writes it like `write(_:id:name:)` (re-encodes: debug seeds
    /// only; real photos and results use `writeOriginal`).
    @discardableResult
    func write(imageData: Data, id: UUID, name: String, maxPixel: CGFloat = 4096) throws -> String {
        guard let image = PhotoPreparation.loadImage(data: imageData, maxPixel: maxPixel)?.cgImage else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return try write(image, id: id, name: name)
    }

    func removeFolder(_ id: UUID) {
        ThumbnailCache.shared.removeFolder(folder(id))
        try? FileManager.default.removeItem(at: folder(id))
    }

    /// Ids of every folder under the root (orphan check).
    func folderIDs() -> [UUID] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names.compactMap(UUID.init(uuidString:))
    }

    // MARK: Trash (delete with Undo)

    /// Moves the folder out of the way (Undo can bring it back); nil when there was none.
    func moveToTrash(_ id: UUID) -> URL? {
        let source = folder(id), target = trash.appendingPathComponent(id.uuidString, isDirectory: true)
        ThumbnailCache.shared.removeFolder(source)
        guard FileManager.default.fileExists(atPath: source.path) else { return nil }
        try? FileManager.default.removeItem(at: target)
        return (try? FileManager.default.moveItem(at: source, to: target)) != nil ? target : nil
    }

    func restoreFromTrash(_ trashed: URL, id: UUID) {
        try? FileManager.default.moveItem(at: trashed, to: folder(id))
    }

    func emptyTrash() {
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: trash.path)) ?? [] {
            try? fm.removeItem(at: trash.appendingPathComponent(name))
        }
    }

    /// Deletes every folder (DEBUG reset).
    func removeAll() {
        for id in folderIDs() { removeFolder(id) }
        emptyTrash()
    }
}

/// What a card shows as its picture.
enum CreationThumbnail: Equatable {
    /// The generated image.
    case after(URL)
    /// The user's photo ("Original" tag): the result was never downloaded or is gone.
    case before(URL)
    /// History only: no files left (look name + date on a glass placeholder).
    case none
}

extension Creation {
    func thumbnail(in files: CreationFiles) -> CreationThumbnail {
        if files.exists(afterPath), let url = files.url(afterPath) { return .after(url) }
        if files.exists(beforePath), let url = files.url(beforePath) { return .before(url) }
        return .none
    }
}

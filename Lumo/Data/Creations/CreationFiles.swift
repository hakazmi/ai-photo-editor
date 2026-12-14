import Foundation
import ImageIO
import UIKit

/// Files of creations: `<root>/<id>/before.jpg` and `after.jpg` (JPEG 0.9, no metadata, so no GPS).
/// The root (Application Support/Creations) is excluded from iCloud backup. Records store paths relative to it.
/// Deleted folders wait in a trash folder until their Undo window ends. Missing files are never an error.
struct CreationFiles: Sendable {
    static let jpegQuality: CGFloat = 0.9
    static let beforeName = "before.jpg"
    static let afterName = "after.jpg"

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

    /// Decodes any image data (upright, ≤ `maxPixel`) and writes it like `write(_:id:name:)`.
    @discardableResult
    func write(imageData: Data, id: UUID, name: String, maxPixel: CGFloat = 4096) throws -> String {
        guard let image = PhotoPreparation.loadImage(data: imageData, maxPixel: maxPixel)?.cgImage else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return try write(image, id: id, name: name)
    }

    func removeFolder(_ id: UUID) {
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

import UIKit

/// Decoded Creations thumbnails, keyed by file path + size, so a row that scrolls back (or a list refresh) doesn't
/// decode the file again. Entries of a creation go when its folder is deleted or trashed (`CreationFiles`).
/// Files under one path never change in place (before = the upload, after = the server's bytes, written once).
final class ThumbnailCache: @unchecked Sendable {
    static let shared = ThumbnailCache()

    private let cache = NSCache<NSString, UIImage>()
    private let lock = NSLock()
    /// Folder path → keys stored for it (NSCache can't be enumerated).
    private var keysByFolder: [String: Set<NSString>] = [:]

    init(countLimit: Int = 200) {
        cache.countLimit = countLimit
    }

    static func key(_ url: URL, maxPixel: CGFloat) -> NSString {
        "\(url.standardizedFileURL.path)|\(Int(maxPixel))" as NSString
    }

    private static func folder(of url: URL) -> String {
        url.standardizedFileURL.deletingLastPathComponent().path
    }

    func image(for url: URL, maxPixel: CGFloat) -> UIImage? {
        cache.object(forKey: Self.key(url, maxPixel: maxPixel))
    }

    func insert(_ image: UIImage, for url: URL, maxPixel: CGFloat) {
        let key = Self.key(url, maxPixel: maxPixel)
        cache.setObject(image, forKey: key)
        lock.lock()
        keysByFolder[Self.folder(of: url), default: []].insert(key)
        lock.unlock()
    }

    /// Drops every entry for files in this folder (a creation was deleted, trashed or cleared).
    func removeFolder(_ folder: URL) {
        let path = folder.standardizedFileURL.path
        lock.lock()
        let keys = keysByFolder.removeValue(forKey: path) ?? []
        lock.unlock()
        for key in keys { cache.removeObject(forKey: key) }
    }

    func removeAll() {
        lock.lock()
        keysByFolder.removeAll()
        lock.unlock()
        cache.removeAllObjects()
    }

    /// From the cache, else decoded off the main thread (ImageIO thumbnail) and stored.
    func load(_ url: URL, maxPixel: CGFloat) async -> UIImage? {
        if let cached = image(for: url, maxPixel: maxPixel) { return cached }
        let image = await Task.detached(priority: .userInitiated) {
            PhotoPreparation.loadImage(url: url, maxPixel: maxPixel)
        }.value
        if let image { insert(image, for: url, maxPixel: maxPixel) }
        return image
    }
}

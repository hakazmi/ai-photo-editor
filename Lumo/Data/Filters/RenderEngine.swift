import CoreImage
import Foundation
import ImageIO
import Metal
import os

/// Renders edits with one shared Metal-backed `CIContext`. Safe to call from any thread;
/// every render is timed (os_signpost + `lastTimings` for the Filter Lab).
final class RenderEngine: @unchecked Sendable {
    static let shared = RenderEngine()

    /// Long side of the working image (the editor preview's largest source; Filter Lab renders).
    static let previewSide: CGFloat = 1600
    /// Long side of filter thumbnails.
    static let thumbnailSide: CGFloat = 180
    /// Exports are capped at this many pixels.
    static let maxExportPixels: CGFloat = 12_000_000
    static let exportQuality: CGFloat = 0.92
    /// Thumbnails rendered at once.
    static let thumbnailConcurrency = 3

    struct Timings: Equatable, Sendable {
        var previewMs: Double?
        /// Running average of every preview render since launch (or `resetPreviewAverage()`).
        var previewAverageMs: Double?
        var previewCount = 0
        var thumbnailBatchMs: Double?
        var thumbnailCount = 0
        var exportMs: Double?
        var exportPixelSize: CGSize?
    }

    struct ExportResult: Sendable {
        let url: URL
        let pixelSize: CGSize
        let bytes: Int
        let milliseconds: Double
        let isDisplayP3: Bool
    }

    enum ExportError: Error {
        case decodeFailed, encodeFailed
    }

    let context: CIContext
    /// The Metal device behind `context` (nil only without Metal); the editor's MTKView draws with it.
    let device: MTLDevice?
    private let catalog: FilterCatalog
    private let luts: LUTCache
    private let signposter = OSSignposter(subsystem: "com.syarix.lumo", category: "RenderEngine")
    private let thumbnailCache = NSCache<NSString, CGImage>()
    private let lock = NSLock()
    private var timings = Timings()
    private var thumbnailKeys: [UUID: Set<String>] = [:]

    init(catalog: FilterCatalog = .shared, luts: LUTCache = .shared) {
        self.catalog = catalog
        self.luts = luts
        let options: [CIContextOption: Any] = [.cacheIntermediates: false, .name: "Lumo.RenderEngine"]
        device = MTLCreateSystemDefaultDevice()
        if let device {
            context = CIContext(mtlDevice: device, options: options)
        } else {
            context = CIContext(options: options)
        }
        thumbnailCache.countLimit = 200
    }

    var lastTimings: Timings {
        lock.withLock { timings }
    }

    func resetPreviewAverage() {
        lock.withLock {
            timings.previewAverageMs = nil
            timings.previewCount = 0
        }
    }

    // MARK: Graph

    /// The edit applied to an upright input (the whole photo at any size): Beautify's face warps (`faces`
    /// normalised), the filter (LUT + its effects at filter intensity), then the Adjust tools. One Core Image graph,
    /// rendered once.
    func image(for state: EditState, input: CIImage, faces: BeautifyFaces = BeautifyFaces()) -> CIImage {
        AdjustPipeline.apply(state, to: filtered(state, input: BeautifyPipeline.apply(state.beautify, faces: faces, to: input)))
    }

    /// The filter stage alone (LUT + the filter's own bloom / vignette / grain at `state.intensity`); the input
    /// when no filter is selected. The editor caches this while only Adjust values change.
    func filtered(_ state: EditState, input: CIImage) -> CIImage {
        let filter = state.filterId.flatMap(catalog.filter(id:))
        let cube = filter.flatMap { luts.cube(named: $0.lut) }
        return FilterPipeline.apply(state, to: input, filter: filter, cube: cube)
    }

    // MARK: Preview

    /// Screen-size render to a CGImage (long side ~1600px): Filter Lab and tests. The editor draws with
    /// `PreviewCompositor` into an MTKView instead.
    func preview(for state: EditState, photo: FilterPhoto, maxSide: CGFloat = RenderEngine.previewSide) async -> CGImage? {
        let interval = signposter.beginInterval("preview")
        let clock = ContinuousClock.now
        defer { signposter.endInterval("preview", interval) }
        guard let base = photo.image(maxSide: maxSide) else { return nil }
        let output = image(for: state, input: CIImage(cgImage: base))
        let result = context.createCGImage(output, from: output.extent, format: .RGBA8, colorSpace: Self.colorSpace(for: photo))
        let ms = clock.duration(to: .now).milliseconds
        lock.withLock {
            timings.previewMs = ms
            timings.previewCount += 1
            let n = Double(timings.previewCount)
            timings.previewAverageMs = ((timings.previewAverageMs ?? 0) * (n - 1) + ms) / n
        }
        return result
    }

    // MARK: Thumbnails

    /// One ~180px thumbnail of the user's photo with `filter` at its default intensity (cached per photo + filter).
    func thumbnail(for photo: FilterPhoto, filter: FilterDefinition) async -> CGImage? {
        let key = "\(photo.id.uuidString)|\(filter.id)" as NSString
        if let cached = thumbnailCache.object(forKey: key) { return cached }
        guard let base = photo.image(maxSide: Self.thumbnailSide) else { return nil }
        let state = EditState(filterId: filter.id, intensity: filter.defaultIntensity)
        let output = image(for: state, input: CIImage(cgImage: base))
        guard let rendered = context.createCGImage(output, from: output.extent, format: .RGBA8,
                                                   colorSpace: Self.colorSpace(for: photo)) else { return nil }
        thumbnailCache.setObject(rendered, forKey: key)
        lock.withLock { _ = thumbnailKeys[photo.id, default: []].insert(key as String) }
        return rendered
    }

    /// Thumbnails for every filter, at most 3 at a time; `onThumbnail` is called as each one is ready
    /// (from a background thread). Times the whole batch.
    func thumbnails(
        for photo: FilterPhoto,
        filters: [FilterDefinition],
        onThumbnail: @escaping @Sendable (String, CGImage) -> Void
    ) async {
        let interval = signposter.beginInterval("thumbnails")
        let clock = ContinuousClock.now
        defer { signposter.endInterval("thumbnails", interval) }

        await withTaskGroup(of: Void.self) { group in
            var pending = filters.makeIterator()
            func addNext() -> Bool {
                guard let filter = pending.next() else { return false }
                group.addTask { [self] in
                    if let image = await thumbnail(for: photo, filter: filter) { onThumbnail(filter.id, image) }
                }
                return true
            }
            for _ in 0..<Self.thumbnailConcurrency where addNext() {}
            while await group.next() != nil {
                _ = addNext()
            }
        }
        let ms = clock.duration(to: .now).milliseconds
        lock.withLock {
            timings.thumbnailBatchMs = ms
            timings.thumbnailCount = filters.count
        }
    }

    /// Drops every cached thumbnail of `photo` (the editor calls this when it closes).
    func releaseThumbnails(for photo: FilterPhoto) {
        let keys = lock.withLock { thumbnailKeys.removeValue(forKey: photo.id) } ?? []
        keys.forEach { thumbnailCache.removeObject(forKey: $0 as NSString) }
    }

    // MARK: Export

    /// Long side that keeps `size` within `maxExportPixels` (never upscales).
    static func exportLongSide(for size: CGSize) -> CGFloat {
        let pixels = size.width * size.height
        let longSide = max(size.width, size.height)
        guard pixels > maxExportPixels else { return longSide }
        var side = (longSide * (maxExportPixels / pixels).squareRoot()).rounded(.down)
        // Rounding of the short side can push it over; step down until it fits.
        while side * (side * min(size.width, size.height) / longSide).rounded() > maxExportPixels { side -= 1 }
        return side
    }

    /// Full-resolution render (capped at 12MP) to a temporary JPEG (q0.92, Display P3 when the source is P3,
    /// no metadata, so no GPS). The original is decoded once, directly at the export size.
    func export(original photo: FilterPhoto, state: EditState) async throws -> ExportResult {
        let interval = signposter.beginInterval("export")
        let clock = ContinuousClock.now
        defer { signposter.endInterval("export", interval) }

        guard let decoded = photo.decode(maxSide: Self.exportLongSide(for: photo.pixelSize)) else { throw ExportError.decodeFailed }
        let output = image(for: state, input: CIImage(cgImage: decoded), faces: photo.beautifyFaces(for: state.beautify)).settingProperties([:])
        let colorSpace = Self.colorSpace(for: photo)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lumo-export-\(UUID().uuidString).jpg")
        let quality = CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String)
        do {
            try context.writeJPEGRepresentation(of: output, to: url, colorSpace: colorSpace, options: [quality: Self.exportQuality])
        } catch {
            throw ExportError.encodeFailed
        }

        let ms = clock.duration(to: .now).milliseconds
        let size = CGSize(width: decoded.width, height: decoded.height)
        lock.withLock {
            timings.exportMs = ms
            timings.exportPixelSize = size
        }
        let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        return ExportResult(url: url, pixelSize: size, bytes: bytes, milliseconds: ms, isDisplayP3: photo.isDisplayP3)
    }

    /// Display P3 for P3 photos, else sRGB: previews, thumbnails and exports use the same.
    static func colorSpace(for photo: FilterPhoto) -> CGColorSpace {
        CGColorSpace(name: photo.isDisplayP3 ? CGColorSpace.displayP3 : CGColorSpace.sRGB)!
    }
}

extension Duration {
    var milliseconds: Double {
        Double(components.seconds) * 1000 + Double(components.attoseconds) / 1e15
    }
}

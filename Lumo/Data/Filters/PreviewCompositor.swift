import CoreImage
import CoreVideo
import Foundation
import Metal
import QuartzCore
import os

/// Draws the editor preview straight into a Metal texture (the MTKView's drawable) with the shared `CIContext`:
/// no CGImage per frame. Only the part of the photo on screen is rendered, at the destination's pixel size.
///
/// GPU caches (one photo, IOSurface-backed):
/// - the upright working image as a texture, per source size (the fitted on-screen size at zoom 1, the 1600px
///   working image when zoomed) — the intensity slider renders the filter on top of it;
/// - the filter stage (LUT + the filter's own effects at its intensity) once the filter and intensity stay the
///   same for two draws — Adjust drags then render only the adjustments on top. Replaced on filter, intensity
///   or source-size change.
///
/// Draws are serial (the MTKView's coordinator never starts one while another is on the GPU).
final class PreviewCompositor: @unchecked Sendable {
    /// Where the photo lands in the destination, in destination pixels.
    struct Viewport: Equatable {
        /// Destination (drawable) size.
        var size: CGSize
        /// The photo fitted into the destination at zoom 1.
        var fitted: CGSize
        var zoom: CGFloat = 1
        /// Pan from centred, y down (as SwiftUI offsets), in pixels.
        var offset: CGSize = .zero

        /// The whole (zoomed, panned) photo in Core Image coordinates (y up).
        var imageRect: CGRect {
            let w = fitted.width * zoom, h = fitted.height * zoom
            let cx = size.width / 2 + offset.width, cy = size.height / 2 - offset.height
            return CGRect(x: cx - w / 2, y: cy - h / 2, width: w, height: h)
        }
    }

    /// Wall time from encoding a draw to the GPU finishing it.
    struct Stats: Equatable, Sendable {
        var lastMs: Double?
        var averageMs: Double?
        var worstMs: Double?
        var count = 0
    }

    private struct RetouchKey: Equatable {
        let side: Int
        let retouch: BeautifyState
        let faces: [FaceLandmarks]
    }

    private struct FilterKey: Equatable {
        let side: Int
        let filterId: String?
        let intensity: Double
        let beautify: BeautifyState
    }

    let photo: FilterPhoto
    let engine: RenderEngine
    let device: MTLDevice
    /// Display P3 for P3 photos, else sRGB (as exports): the drawable's colour space.
    let colorSpace: CGColorSpace

    /// Called on the main thread when a sharp-zoom region is ready (the view redraws).
    var onSharpRegionReady: (() -> Void)?
    /// Off: zoom always upscales the working image (DEBUG `-noSharpZoom`, before/after screenshots).
    var isSharpZoomEnabled = true
    /// Sharp zoom state (see `PreviewCompositor+SharpZoom.swift`), guarded by `sharpLock`.
    let sharpLock = NSLock()
    var sharpRegion: SharpRegion?
    /// The original decoded once at ≤ `zoomSourceMaxSide` (8-bit GPU buffer) while zoomed in; regions are cropped from it.
    var zoomSource: CIImage?
    /// Serialises the one decode of `zoomSource` (a cancelled task may still be decoding).
    let zoomSourceLock = NSLock()
    var sharpPending: (virtualSize: CGSize, rect: CGRect, task: Task<Void, Never>)?

    private let queue: MTLCommandQueue
    let workingSpace: CGColorSpace
    private let signposter = OSSignposter(subsystem: "com.syarix.lumo", category: "Preview")
    private let lock = NSLock()
    private var stats = Stats()
    private var sources: [Int: CIImage] = [:]
    private var filteredCache: (key: FilterKey, image: CIImage)?
    /// Retouch on the source, kept while only shape sliders (or the filter / Adjust) change.
    private var retouchCache: (key: RetouchKey, image: CIImage)?
    private var lastRetouchKey: RetouchKey?
    private var lastFilterKey: FilterKey?

    init?(photo: FilterPhoto, engine: RenderEngine = .shared) {
        guard let device = engine.device, let queue = device.makeCommandQueue() else { return nil }
        self.photo = photo
        self.engine = engine
        self.device = device
        self.queue = queue
        colorSpace = RenderEngine.colorSpace(for: photo)
        workingSpace = engine.context.workingColorSpace ?? CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
        queue.label = "Lumo.Preview"
    }

    var lastStats: Stats { lock.withLock { stats } }

    func resetStats() { lock.withLock { stats = Stats() } }

    /// Drops the GPU caches (editor closed / memory warning); the next draw rebuilds what it needs.
    func releaseCaches() {
        dropSharpRegion()
        sources.removeAll()
        filteredCache = nil
        lastFilterKey = nil
        retouchCache = nil
        lastRetouchKey = nil
    }

    // MARK: Drawing

    /// Encodes one frame of `state` (or the untouched photo when `showOriginal`) into `drawable`, presents it
    /// when `present`, and commits. `completion` runs on a Metal thread once the GPU finished.
    /// Returns false when nothing could be encoded (no source yet).
    /// (Core Image writes a drawable's texture top row first — unlike a plain texture — so no flip is needed.)
    @discardableResult
    func draw(_ state: EditState, showOriginal: Bool, viewport: Viewport, to drawable: CAMetalDrawable,
              present: Bool = true, completion: (@Sendable () -> Void)? = nil) -> Bool {
        let texture = drawable.texture
        let signpost = signposter.beginInterval("previewDraw")
        let start = ContinuousClock.now
        guard let buffer = queue.makeCommandBuffer(),
              let picture = image(state, showOriginal: showOriginal, viewport: viewport)
        else {
            signposter.endInterval("previewDraw", signpost)
            return false
        }
        let bounds = CGRect(x: 0, y: 0, width: texture.width, height: texture.height)
        let frame = picture.cropped(to: bounds).composited(over: CIImage(color: .clear).cropped(to: bounds))
        engine.context.render(frame, to: texture, commandBuffer: buffer, bounds: bounds, colorSpace: colorSpace)
        if present { buffer.present(drawable) }
        let signposter = signposter
        buffer.addCompletedHandler { [weak self] _ in
            signposter.endInterval("previewDraw", signpost)
            self?.record(start.duration(to: .now).milliseconds)
            completion?()
        }
        buffer.commit()
        return true
    }

    /// The frame's graph, placed and cropped to the viewport (only the visible part gets rendered).
    func image(_ state: EditState, showOriginal: Bool, viewport: Viewport) -> CIImage? {
        let side = sourceSide(for: viewport)
        guard let source = source(side: side) else { return nil }
        let sharp = sharpImage(state, showOriginal: showOriginal, viewport: viewport)
        if let sharp, sharp.coversView { return sharp.image }
        var picture = source
        if !showOriginal, state.isEdited {
            picture = AdjustPipeline.apply(state, to: filterStage(state, source: source, side: side))
        }
        let rect = viewport.imageRect
        let place = CGAffineTransform(translationX: rect.minX, y: rect.minY)
            .scaledBy(x: rect.width / source.extent.width, y: rect.height / source.extent.height)
        let upscaled = picture.transformed(by: place, highQualityDownsample: true)
            .cropped(to: CGRect(origin: .zero, size: viewport.size))
        // A sharp region that covers only part of the view (panned past it, a new one is on its way).
        return sharp.map { $0.image.composited(over: upscaled) } ?? upscaled
    }

    /// The fitted on-screen size at zoom 1 (no wasted pixels), the full working image when zoomed in.
    func sourceSide(for viewport: Viewport) -> Int {
        let full = Int(min(RenderEngine.previewSide, photo.longSide).rounded())
        guard viewport.zoom <= 1.001 else { return full }
        let fitted = Int(max(viewport.fitted.width, viewport.fitted.height).rounded(.up))
        return max(min(full, fitted), 1)
    }

    // MARK: Caches

    private func source(side: Int) -> CIImage? {
        if let cached = sources[side] { return cached }
        guard let base = photo.image(maxSide: RenderEngine.previewSide) else { return nil }
        var image = CIImage(cgImage: base)
        let long = max(image.extent.width, image.extent.height)
        if CGFloat(side) < long {
            let scale = CGFloat(side) / long
            let size = CGRect(x: 0, y: 0, width: (image.extent.width * scale).rounded(), height: (image.extent.height * scale).rounded())
            image = image.clampedToExtent()
                .applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1])
                .cropped(to: size)
        }
        guard let cached = texture(of: image) else { return image }
        sources = [side: cached]   // one size at a time
        if filteredCache?.key.side != side { filteredCache = nil }
        if retouchCache?.key.side != side { retouchCache = nil }
        return cached
    }

    /// Beautify's warp + the filter. Cached when Beautify, the filter and intensity match the previous draw (an
    /// Adjust drag), live otherwise (the intensity or eye-size slider changes it every frame).
    private func filterStage(_ state: EditState, source: CIImage, side: Int) -> CIImage {
        guard state.filterId != nil || state.hasBeautify else { return source }
        let key = FilterKey(side: side, filterId: state.filterId, intensity: state.intensity, beautify: state.beautify)
        if let cached = filteredCache, cached.key == key { return cached.image }
        let warped = BeautifyPipeline.apply(state.beautify.shapeOnly, faces: photo.faces,
                                            to: retouchStage(state.beautify, source: source, side: side))
        let live = engine.filtered(state, input: warped).cropped(to: source.extent)
        defer { lastFilterKey = key }
        guard key == lastFilterKey, let cached = texture(of: live) else { return live }
        filteredCache = (key, cached)
        return cached
    }

    /// Retouch on the source (original pixels, before the warps). Cached as a texture once the Retouch values hold
    /// for two draws, so dragging Eyes / Nose / Lips / Face only warps; a Retouch drag, other faces or another size
    /// rebuild it (one compositor = one photo).
    private func retouchStage(_ beautify: BeautifyState, source: CIImage, side: Int) -> CIImage {
        let retouch = beautify.retouchOnly
        guard !retouch.isEmpty else { return source }
        let faces = photo.faces
        let key = RetouchKey(side: side, retouch: retouch, faces: faces)
        if let cached = retouchCache, cached.key == key { return cached.image }
        let live = RetouchPipeline.apply(retouch, faces: faces, retouch: photo.retouchFaces(), to: source)
        defer { lastRetouchKey = key }
        guard key == lastRetouchKey, let cached = texture(of: live) else { return live }
        retouchCache = (key, cached)
        return cached
    }

    /// Renders `image` (extent at the origin) once into a half-float, IOSurface-backed (GPU-resident) pixel buffer
    /// in the working space. Pixel buffers keep orientation both ways (Metal texture round trips through Core Image
    /// don't, consistently). Runs on the GPU and waits for it: only on a cache miss, never per drag frame.
    func texture(of image: CIImage) -> CIImage? {
        let width = Int(image.extent.width), height = Int(image.extent.height)
        guard width > 0, height > 0 else { return nil }
        let attributes: [CFString: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
            kCVPixelBufferMetalCompatibilityKey: true,
        ]
        var buffer: CVPixelBuffer?
        guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_64RGBAHalf, attributes as CFDictionary, &buffer) == kCVReturnSuccess,
              let buffer else { return nil }
        engine.context.render(image, to: buffer, bounds: CGRect(x: 0, y: 0, width: width, height: height), colorSpace: workingSpace)
        return CIImage(cvPixelBuffer: buffer, options: [.colorSpace: workingSpace])
    }

    private func record(_ ms: Double) {
        lock.withLock {
            stats.lastMs = ms
            stats.count += 1
            let n = Double(stats.count)
            stats.averageMs = ((stats.averageMs ?? 0) * (n - 1) + ms) / n
            stats.worstMs = max(stats.worstMs ?? 0, ms)
        }
    }
}

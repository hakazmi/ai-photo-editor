import CoreImage
import Foundation

/// Sharp zoom: past 1.3× the 1600px working image would be upscaled (soft, even for a 12 MP photo). Instead the
/// original is decoded ONCE at ≤ 4096px long side (`zoomSource`, an 8-bit GPU buffer, ~48 MB for 4096×3072) when the
/// zoom first passes 1.3×, and the visible region (plus a margin for blurs) is cropped from it at screen resolution
/// for every pan / pinch and kept as a GPU buffer. The filter + adjust chain then runs on a
/// virtual full-size canvas (that region, edge-clamped, at its place in the whole photo), so vignette centres and
/// size-dependent radii are exactly those of the whole image at that resolution. Built in the background after the
/// zoom / pan settles; until then the upscaled frame stays on screen. Region and source are dropped on zoom-out and
/// when the editor closes (`releaseCaches`).
extension PreviewCompositor {
    /// One decoded region at one resolution.
    struct SharpRegion {
        /// The whole photo at the region's resolution.
        let virtualSize: CGSize
        /// The decoded part, in virtual coordinates (y up).
        let rect: CGRect
        /// The region's pixels, placed at `rect`.
        let image: CIImage
    }

    static let sharpZoomThreshold: CGFloat = 1.3
    /// Long side of the one decode of the original used while zoomed in.
    static let zoomSourceMaxSide: CGFloat = 4096

    /// Long side of `zoomSource`: the original when it fits 4096px; else 1/2, 1/4 or 1/8 of it when that is still
    /// ≥ 90% of 4096 (JPEG/HEIF decode straight at that scale — a 48 MP photo never exists at full size); else 4096.
    var zoomSourceLongSide: CGFloat {
        let long = photo.longSide, cap = Self.zoomSourceMaxSide
        guard long > cap else { return long }
        let factor = [2, 4, 8].map(CGFloat.init).first { long / $0 <= cap } ?? 8
        return long / factor >= cap * 0.9 ? (long / factor).rounded(.down) : cap
    }

    /// Size of `zoomSource`.
    var zoomSourceSize: CGSize {
        let k = zoomSourceLongSide / photo.longSide
        return CGSize(width: (photo.pixelSize.width * k).rounded(), height: (photo.pixelSize.height * k).rounded())
    }

    /// True when this viewport would upscale the working image and the original has more pixels to show.
    func needsSharp(_ viewport: Viewport) -> Bool {
        guard isSharpZoomEnabled, viewport.zoom > Self.sharpZoomThreshold else { return false }
        let working = min(RenderEngine.previewSide, photo.longSide)
        let shown = max(viewport.imageRect.width, viewport.imageRect.height)
        return shown > working * 1.05 && min(photo.longSide, Self.zoomSourceMaxSide) > working * 1.05
    }

    /// The whole photo at screen resolution for this zoom, capped at the zoom source's size.
    func sharpVirtualSize(for viewport: Viewport) -> CGSize {
        let source = zoomSourceSize
        let k = min(1, viewport.imageRect.width / source.width)
        return CGSize(width: (source.width * k).rounded(), height: (source.height * k).rounded())
    }

    /// The part of the photo on screen, in the coordinates of the photo at `virtualSize`.
    func visibleRect(_ viewport: Viewport, virtualSize: CGSize) -> CGRect {
        let rect = viewport.imageRect
        let sx = virtualSize.width / rect.width, sy = virtualSize.height / rect.height
        let visible = CGRect(x: -rect.minX * sx, y: -rect.minY * sy, width: viewport.size.width * sx, height: viewport.size.height * sy)
        return visible.intersection(CGRect(origin: .zero, size: virtualSize))
    }

    /// The sharp frame for `viewport` when a region at a close enough resolution exists (else nil, and one is
    /// requested). `coversView`: the region holds everything on screen (no upscaled frame needed underneath).
    func sharpImage(_ state: EditState, showOriginal: Bool, viewport: Viewport) -> (image: CIImage, coversView: Bool)? {
        guard needsSharp(viewport) else {
            dropSharpRegion()
            return nil
        }
        let wanted = sharpVirtualSize(for: viewport)
        let region = sharpLock.withLock { sharpRegion }
        guard let region, abs(wanted.width / region.virtualSize.width - 1) < 0.15 else {
            requestSharpRegion(viewport, virtualSize: wanted)
            return nil
        }
        let size = region.virtualSize
        let visible = visibleRect(viewport, virtualSize: size)
        let covers = region.rect.insetBy(dx: -1, dy: -1).contains(visible)
        if !covers || abs(wanted.width / size.width - 1) > 0.02 { requestSharpRegion(viewport, virtualSize: wanted) }

        let canvas = region.image.clampedToExtent().cropped(to: CGRect(origin: .zero, size: size))
        let picture = !showOriginal && state.isEdited ? engine.image(for: state, input: canvas, faces: photo.beautifyFaces(for: state.beautify)) : canvas
        let rect = viewport.imageRect
        let place = CGAffineTransform(translationX: rect.minX, y: rect.minY)
            .scaledBy(x: rect.width / size.width, y: rect.height / size.height)
        let screen = CGRect(origin: .zero, size: viewport.size)
        // Partly covered: only the region's own pixels (blurs near its edges see clamped pixels — keep them out).
        let shown = covers ? screen : region.rect.insetBy(dx: sharpMargin(size) / 2, dy: sharpMargin(size) / 2).applying(place).intersection(screen)
        return (picture.transformed(by: place, highQualityDownsample: true).cropped(to: shown), covers)
    }

    func dropSharpRegion() {
        sharpLock.withLock {
            sharpPending?.task.cancel()
            sharpPending = nil
            sharpRegion = nil
        }
        zoomSourceLock.withLock { zoomSource = nil }
    }

    /// Waits for the region being built, if any (tests).
    func waitForSharpRegion() async {
        let task = sharpLock.withLock { sharpPending?.task }
        await task?.value
    }

    private func sharpMargin(_ size: CGSize) -> CGFloat {
        max(64, 0.06 * max(size.width, size.height))
    }

    private func requestSharpRegion(_ viewport: Viewport, virtualSize: CGSize) {
        let visible = visibleRect(viewport, virtualSize: virtualSize)
        guard !visible.isEmpty else { return }
        let margin = sharpMargin(virtualSize)
        let rect = visible.insetBy(dx: -margin, dy: -margin).intersection(CGRect(origin: .zero, size: virtualSize)).integral
        sharpLock.withLock {
            if let pending = sharpPending, pending.virtualSize == virtualSize, pending.rect.contains(visible) { return }
            sharpPending?.task.cancel()
            let task = Task.detached(priority: .userInitiated) { [weak self] in
                try? await Task.sleep(for: .milliseconds(120))   // let a pinch / pan settle
                guard !Task.isCancelled, let self, let image = self.decodeRegion(rect, virtualSize: virtualSize) else { return }
                let isCurrent = self.sharpLock.withLock {
                    guard !Task.isCancelled, self.sharpPending?.rect == rect, self.sharpPending?.virtualSize == virtualSize else { return false }
                    self.sharpRegion = SharpRegion(virtualSize: virtualSize, rect: rect, image: image)
                    self.sharpPending = nil
                    return true
                }
                if isCurrent { DispatchQueue.main.async { self.onSharpRegionReady?() } }
            }
            sharpPending = (virtualSize, rect, task)
        }
    }

    /// The original at ≤ 4096px, decoded on first use and kept until zoom-out (ImageIO scales while decoding, so
    /// a 48 MP JPEG never exists at full size in memory).
    func loadZoomSource() -> CIImage? {
        zoomSourceLock.withLock {
            if let zoomSource { return zoomSource }
            zoomSource = photo.decode(maxSide: zoomSourceLongSide).flatMap(Self.pixelBuffer)
            return zoomSource
        }
    }

    /// Draws `image` into an 8-bit BGRA IOSurface buffer (Display P3) on the CPU: no Core Image intermediates.
    private static func pixelBuffer(_ image: CGImage) -> CIImage? {
        let attributes: [CFString: Any] = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary, kCVPixelBufferMetalCompatibilityKey: true]
        var buffer: CVPixelBuffer?
        guard let space = CGColorSpace(name: CGColorSpace.displayP3),
              CVPixelBufferCreate(nil, image.width, image.height, kCVPixelFormatType_32BGRA, attributes as CFDictionary, &buffer) == kCVReturnSuccess,
              let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: image.width, height: image.height,
                                      bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: space, bitmapInfo: info)
        else { return nil }
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return CIImage(cvPixelBuffer: buffer, options: [.colorSpace: space])
    }

    /// `rect` of the photo at `virtualSize`, cropped from the zoom source, as a GPU buffer placed at `rect`.
    private func decodeRegion(_ rect: CGRect, virtualSize: CGSize) -> CIImage? {
        guard let full = loadZoomSource() else { return nil }
        let scale = virtualSize.width / full.extent.width
        let scaled = full.clampedToExtent()
            .applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1])
        let region = scaled.cropped(to: rect).transformed(by: CGAffineTransform(translationX: -rect.minX, y: -rect.minY))
        return texture(of: region)?.transformed(by: CGAffineTransform(translationX: rect.minX, y: rect.minY))
    }
}

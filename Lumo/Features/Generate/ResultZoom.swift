import SwiftUI

/// Zoom + pan of the Result image inside its card. Points are relative to the card's centre; the content (the photo,
/// `scaledToFill` in the card) is drawn as `scaleEffect(scale)` then `offset(offset)`, so a content point q shows at
/// `q * scale + offset`.
struct ZoomState: Equatable {
    var scale: CGFloat = 1
    var offset: CGSize = .zero

    static let identity = ZoomState()
}

/// The pure zoom math (unit-tested).
enum ZoomMath {
    static let minScale: CGFloat = 1
    static let maxScale: CGFloat = 5
    static let doubleTapScale: CGFloat = 2.5
    /// How far below 1× a pinch may go before it springs back (feels elastic, not stuck).
    static let pinchFloor: CGFloat = 0.6

    /// The offset limited so the scaled image always covers the card (no empty edges): |offset| ≤ size·(scale−1)/2.
    static func clamp(_ offset: CGSize, scale: CGFloat, in size: CGSize) -> CGSize {
        let maxX = max(0, size.width * (scale - 1) / 2)
        let maxY = max(0, size.height * (scale - 1) / 2)
        return CGSize(width: min(max(offset.width, -maxX), maxX), height: min(max(offset.height, -maxY), maxY))
    }

    /// The offset after zooming from `start` to `scale`, keeping the content under `anchor` where it is.
    static func zoom(from start: ZoomState, to scale: CGFloat, anchor: CGPoint) -> CGSize {
        let ratio = scale / start.scale
        return CGSize(width: anchor.x - (anchor.x - start.offset.width) * ratio,
                      height: anchor.y - (anchor.y - start.offset.height) * ratio)
    }

    /// The scale during a pinch: the start scale times the magnification, between `pinchFloor` and `maxScale`.
    static func pinchScale(start: CGFloat, magnification: CGFloat) -> CGFloat {
        min(max(start * magnification, pinchFloor), maxScale)
    }

    /// One pinch step: new scale, offset anchored at the pinch point and clamped.
    static func pinch(from start: ZoomState, magnification: CGFloat, anchor: CGPoint, in size: CGSize) -> ZoomState {
        let scale = pinchScale(start: start.scale, magnification: magnification)
        let offset = clamp(zoom(from: start, to: scale, anchor: anchor), scale: max(scale, 1), in: size)
        return ZoomState(scale: scale, offset: scale < 1 ? .zero : offset)
    }

    /// After a pinch: below 1× back to 1×, else the same zoom with a clamped offset.
    static func settle(_ state: ZoomState, in size: CGSize) -> ZoomState {
        guard state.scale > minScale else { return .identity }
        let scale = min(state.scale, maxScale)
        return ZoomState(scale: scale, offset: clamp(state.offset, scale: scale, in: size))
    }

    /// A one-finger pan (only when zoomed in).
    static func pan(from start: CGSize, translation: CGSize, scale: CGFloat, in size: CGSize) -> CGSize {
        clamp(CGSize(width: start.width + translation.width, height: start.height + translation.height),
              scale: scale, in: size)
    }

    /// Double-tap: zoomed in → back to 1×; at 1× → 2.5× centred on the tapped point.
    static func doubleTap(_ state: ZoomState, at point: CGPoint, in size: CGSize) -> ZoomState {
        guard state.scale <= minScale + 0.01 else { return .identity }
        let offset = zoom(from: .identity, to: doubleTapScale, anchor: point)
        return ZoomState(scale: doubleTapScale, offset: clamp(offset, scale: doubleTapScale, in: size))
    }

    /// A point in the card's own coordinates → relative to its centre.
    static func centred(_ location: CGPoint, in size: CGSize) -> CGPoint {
        CGPoint(x: location.x - size.width / 2, y: location.y - size.height / 2)
    }
}

/// Pinch (anchored at the fingers), one-finger pan when zoomed, double-tap 1× ↔ 2.5×. Attach to the card itself (the
/// clipped frame), not to the transformed photo; only `zoom` changes during a gesture (no re-decoding).
struct ResultZoomGestures: ViewModifier {
    @Binding var zoom: ZoomState
    var isEnabled: Bool

    @State private var size: CGSize = .zero
    @State private var pinchStart: ZoomState?
    @State private var panStart: CGSize?

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGSize.self, of: \.size) { size = $0 }
            .gesture(SimultaneousGesture(pinch, pan), isEnabled: isEnabled)
            .simultaneousGesture(doubleTap, isEnabled: isEnabled)
    }

    private var pinch: some Gesture {
        MagnifyGesture(minimumScaleDelta: 0)
            .onChanged { value in
                let start = pinchStart ?? zoom
                if pinchStart == nil { pinchStart = zoom }
                zoom = ZoomMath.pinch(from: start, magnification: value.magnification,
                                      anchor: ZoomMath.centred(value.startLocation, in: size), in: size)
            }
            .onEnded { _ in
                pinchStart = nil
                panStart = nil
                withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { zoom = ZoomMath.settle(zoom, in: size) }
            }
    }

    private var pan: some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { value in
                guard pinchStart == nil, zoom.scale > ZoomMath.minScale else { return }
                let start = panStart ?? zoom.offset
                if panStart == nil { panStart = zoom.offset }
                zoom.offset = ZoomMath.pan(from: start, translation: value.translation, scale: zoom.scale, in: size)
            }
            .onEnded { _ in panStart = nil }
    }

    private var doubleTap: some Gesture {
        SpatialTapGesture(count: 2)
            .onEnded { value in
                withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                    zoom = ZoomMath.doubleTap(zoom, at: ZoomMath.centred(value.location, in: size), in: size)
                }
            }
    }
}

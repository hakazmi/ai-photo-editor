import MetalKit
import SwiftUI

/// The editor photo drawn by `PreviewCompositor` into an `MTKView` (no CGImage per frame). Fills its frame; the
/// photo sits at `fitted` size (points, centred) × `zoom`, moved by `offset`. Animatable, so a SwiftUI spring
/// on zoom / offset (double-tap reset) redraws every frame at screen resolution.
struct MetalPhotoView: View, Animatable {
    let compositor: PreviewCompositor
    let state: EditState
    let showOriginal: Bool
    let fitted: CGSize
    var zoom: CGFloat
    var offset: CGSize

    var animatableData: AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>> {
        get { AnimatablePair(zoom, AnimatablePair(offset.width, offset.height)) }
        set {
            zoom = newValue.first
            offset = CGSize(width: newValue.second.first, height: newValue.second.second)
        }
    }

    var body: some View {
        MetalPhotoSurface(frame: .init(state: state, showOriginal: showOriginal, fitted: fitted, zoom: zoom, offset: offset),
                          compositor: compositor)
    }
}

/// Draws on demand only (`isPaused`, `enableSetNeedsDisplay`): one draw per display frame at most, never while
/// the previous one is still on the GPU; the newest frame wins.
private struct MetalPhotoSurface: UIViewRepresentable {
    struct Frame: Equatable {
        var state: EditState
        var showOriginal: Bool
        var fitted: CGSize
        var zoom: CGFloat
        var offset: CGSize
    }

    let frame: Frame
    let compositor: PreviewCompositor
    @Environment(\.displayScale) private var displayScale

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: compositor.device)
        view.isPaused = true
        view.enableSetNeedsDisplay = true
        view.framebufferOnly = false   // Core Image writes the drawable with compute kernels
        view.colorPixelFormat = .bgra8Unorm
        view.isOpaque = false
        view.backgroundColor = .clear
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        view.isUserInteractionEnabled = false   // pinch / pan / double-tap stay with SwiftUI
        (view.layer as? CAMetalLayer)?.colorspace = compositor.colorSpace
        view.delegate = context.coordinator
        return view
    }

    func updateUIView(_ view: MTKView, context: Context) {
        if view.contentScaleFactor != displayScale { view.contentScaleFactor = displayScale }
        let coordinator = context.coordinator
        if coordinator.compositor !== compositor {
            coordinator.compositor = compositor
            compositor.onSharpRegionReady = { [weak coordinator, weak view] in
                guard let coordinator, let view else { return }
                coordinator.requestDraw(view)
            }
            (view.layer as? CAMetalLayer)?.colorspace = compositor.colorSpace
            coordinator.frame = nil
        }
        guard coordinator.frame != frame else { return }
        coordinator.frame = frame
        coordinator.requestDraw(view)
    }

    @MainActor
    final class Coordinator: NSObject, MTKViewDelegate {
        var compositor: PreviewCompositor?
        var frame: Frame?
        private var inFlight = false
        private var needsRedraw = false

        func requestDraw(_ view: MTKView) {
            if inFlight { needsRedraw = true } else { view.setNeedsDisplay() }
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
            requestDraw(view)
        }

        func draw(in view: MTKView) {
            if inFlight {
                needsRedraw = true
                return
            }
            guard let compositor, let frame, let drawable = view.currentDrawable else { return }
            let scale = view.contentScaleFactor
            let viewport = PreviewCompositor.Viewport(
                size: CGSize(width: drawable.texture.width, height: drawable.texture.height),
                fitted: CGSize(width: frame.fitted.width * scale, height: frame.fitted.height * scale),
                zoom: frame.zoom,
                offset: CGSize(width: frame.offset.width * scale, height: frame.offset.height * scale)
            )
            inFlight = true
            let drew = compositor.draw(frame.state, showOriginal: frame.showOriginal, viewport: viewport,
                                       to: drawable) { [weak self, weak view] in
                Task { @MainActor in
                    guard let self else { return }
                    self.inFlight = false
                    if self.needsRedraw, let view {
                        self.needsRedraw = false
                        view.setNeedsDisplay()
                    }
                }
            }
            if !drew { inFlight = false }
        }
    }
}

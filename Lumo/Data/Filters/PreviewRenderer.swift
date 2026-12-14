import CoreGraphics
import QuartzCore

/// Live preview for slider dragging: requests are coalesced (latest wins), at most one render is in
/// flight, and a new render starts at most once per display frame (driven by a `CADisplayLink`, so it
/// follows the screen's refresh rate, ProMotion included). The display link only runs while work is pending.
@MainActor
final class PreviewRenderer: NSObject {
    /// Called on the main actor with each finished render and the state it shows.
    var onImage: ((CGImage, EditState) -> Void)?

    private let engine: RenderEngine
    private var pending: (state: EditState, photo: FilterPhoto, maxSide: CGFloat)?
    private var isRendering = false
    private var displayLink: CADisplayLink?

    init(engine: RenderEngine = .shared) {
        self.engine = engine
    }

    /// Queue a render of `state` (long side ≤ `maxSide`); replaces any request that hasn't started yet.
    func request(_ state: EditState, photo: FilterPhoto, maxSide: CGFloat = RenderEngine.previewSide) {
        pending = (state, photo, maxSide)
        startDisplayLinkIfNeeded()
    }

    func cancel() {
        pending = nil
        stopDisplayLink()
    }

    private func startDisplayLinkIfNeeded() {
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(frame))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    @objc private func frame() {
        guard !isRendering else { return }
        guard let next = pending else {
            stopDisplayLink()
            return
        }
        pending = nil
        isRendering = true
        Task {
            let image = await engine.preview(for: next.state, photo: next.photo, maxSide: next.maxSide)
            isRendering = false
            if let image { onImage?(image, next.state) }
        }
    }
}

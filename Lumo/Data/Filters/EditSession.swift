import CoreGraphics
import Foundation
import Observation

/// One photo being edited: the encoded original (decoded only at preview/thumbnail size, and at full size
/// once per export), one ~1600px working image, the current `EditState`, undo/redo and per-filter intensity memory.
///
/// Undo steps (one shared history, max 30) are recorded on filter changes, on slider release (intensity or an
/// Adjust tool), on a double-tap reset and on "Reset all" — not on every drag tick.
@MainActor
@Observable
final class EditSession {
    let photo: FilterPhoto
    let catalog: FilterCatalog

    private(set) var state = EditState.original
    private(set) var history = EditHistory()
    /// Upright original at preview size (the working image; strip "None" thumbnail).
    private(set) var original: CGImage?
    /// Draws `state` into the editor's MTKView (nil until the working image is loaded, and in logic-only tests).
    private(set) var compositor: PreviewCompositor?
    /// Thumbnails rendered so far, by filter id (visible cells first).
    private(set) var thumbnails: [String: CGImage] = [:]
    /// The Adjust tool shown in the panel (Grain the first time; remembered for this photo).
    var selectedAdjustTool: AdjustTool = .grain
    /// Set when undo/redo changed an adjustment: the editor switches to Adjust and selects `tool`.
    private(set) var adjustFocus: AdjustFocus?

    struct AdjustFocus: Equatable {
        let tool: AdjustTool
        let serial: Int
    }

    /// The last committed state (the slider may move `state` away from it until release).
    @ObservationIgnored private var committed = EditState.original
    @ObservationIgnored private var intensities: [String: Double] = [:]
    @ObservationIgnored private let engine: RenderEngine
    @ObservationIgnored private let renderPreviews: Bool
    @ObservationIgnored private var thumbnailQueue: [String] = []
    @ObservationIgnored private var requestedThumbnails: Set<String> = []
    @ObservationIgnored private var runningThumbnails = 0
    @ObservationIgnored private var isReleased = false

    /// `renderPreviews: false` skips the Metal preview (unit tests of the edit logic).
    init(photo: FilterPhoto, catalog: FilterCatalog = .shared, engine: RenderEngine = .shared, renderPreviews: Bool = true) {
        self.photo = photo
        self.catalog = catalog
        self.engine = engine
        self.renderPreviews = renderPreviews
    }

    var selectedFilter: FilterDefinition? { state.filterId.flatMap(catalog.filter(id:)) }
    var canUndo: Bool { history.canUndo }
    var canRedo: Bool { history.canRedo }
    /// True when leaving would lose something (a filter and/or any adjustment).
    var hasEdits: Bool { state.isEdited }

    /// Intensity the filter starts at when selected: its last value for this photo, else its default.
    func rememberedIntensity(for filter: FilterDefinition) -> Double {
        intensities[filter.id] ?? filter.defaultIntensity
    }

    // MARK: Loading

    func load() async {
        guard original == nil else { return }
        let photo = photo
        original = await Task.detached(priority: .userInitiated) { photo.image(maxSide: RenderEngine.previewSide) }.value
        if renderPreviews, !isReleased {
            compositor = PreviewCompositor(photo: photo, engine: engine)
            compositor?.isSharpZoomEnabled = !DebugLaunch.flag("noSharpZoom")
        }
    }

    /// Frees the working image and thumbnails (the editor closed). The session can't be used afterwards.
    func release() {
        isReleased = true
        compositor?.releaseCaches()
        compositor = nil
        thumbnailQueue.removeAll()
        thumbnails = [:]
        original = nil
        engine.releaseThumbnails(for: photo)
        photo.releaseCaches()
    }

    // MARK: Editing

    /// Applies `filter` (nil = None) at its remembered intensity; one undo step.
    func select(_ filter: FilterDefinition?) {
        guard filter?.id != state.filterId else { return }
        commit()
        let next = EditState(filterId: filter?.id, intensity: filter.map(rememberedIntensity(for:)) ?? 0,
                             adjustments: state.adjustments)
        history.record(state)
        apply(next)
    }

    /// Live slider value (renders, no undo step).
    func setIntensity(_ value: Double) {
        guard let id = state.filterId else { return }
        let clamped = min(max(value, 0), 1)
        guard clamped != state.intensity else { return }
        state.intensity = clamped
        intensities[id] = clamped
    }

    /// Slider released: records one undo step if anything changed since the last commit.
    func commit() {
        guard state != committed else { return }
        history.record(committed)
        committed = state
    }

    func commitIntensity() { commit() }

    /// Double-tap: back to the filter's default (one undo step).
    func resetIntensity() {
        guard let filter = selectedFilter else { return }
        setIntensity(filter.defaultIntensity)
        commitIntensity()
    }

    // MARK: Adjust

    /// Live Adjust slider value (renders, no undo step).
    func setAdjustment(_ tool: AdjustTool, _ value: Int) {
        guard state[tool] != value else { return }
        state[tool] = value
    }

    /// Double-tap on the Adjust slider: the tool back to 0 (one undo step).
    func resetAdjustment(_ tool: AdjustTool) {
        commit()
        setAdjustment(tool, 0)
        commit()
    }

    /// "Reset": every adjustment back to 0 in one undo step (the filter stays).
    func resetAllAdjustments() {
        commit()
        guard state.hasAdjustments else { return }
        state.resetAdjustments()
        commit()
    }

    /// Sets several adjustments at once as one undo step (DEBUG `-adjust`).
    func applyAdjustments(_ values: [AdjustTool: Int]) {
        commit()
        values.forEach { state[$0.key] = $0.value }
        commit()
    }

    // MARK: Undo

    func undo() {
        commit()
        guard let previous = history.undo(from: state) else { return }
        focusChangedAdjustment(from: state, to: previous)
        apply(previous)
    }

    func redo() {
        commit()
        guard let next = history.redo(from: state) else { return }
        focusChangedAdjustment(from: state, to: next)
        apply(next)
    }

    private func focusChangedAdjustment(from current: EditState, to next: EditState) {
        guard let tool = next.changedTools(comparedTo: current).first else { return }
        selectedAdjustTool = tool
        adjustFocus = AdjustFocus(tool: tool, serial: (adjustFocus?.serial ?? 0) + 1)
    }

    private func apply(_ next: EditState) {
        state = next
        committed = next
        if let id = next.filterId { intensities[id] = next.intensity }
    }

    // MARK: Thumbnails

    /// Queues a filter's thumbnail; the most recently requested (= just scrolled into view) render first, 3 at a time.
    func requestThumbnail(_ filterId: String) {
        guard !isReleased, thumbnails[filterId] == nil, requestedThumbnails.insert(filterId).inserted else { return }
        thumbnailQueue.append(filterId)
        pumpThumbnails()
    }

    private func pumpThumbnails() {
        while runningThumbnails < RenderEngine.thumbnailConcurrency, let id = thumbnailQueue.popLast() {
            guard let filter = catalog.filter(id: id) else { continue }
            runningThumbnails += 1
            let photo = photo, engine = engine
            Task {
                let image = await engine.thumbnail(for: photo, filter: filter)
                runningThumbnails -= 1
                if let image, !isReleased { thumbnails[id] = image }
                pumpThumbnails()
            }
        }
    }

    // MARK: Export

    /// Full-resolution render of the current state (≤ 12 MP JPEG in the temp directory).
    func export() async throws -> RenderEngine.ExportResult {
        commit()
        return try await engine.export(original: photo, state: state)
    }
}

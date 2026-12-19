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

    /// Beautify: face detection (once per photo, after the working image loads), the face being edited (largest
    /// first) and which eye(s) the slider moves. See `EditSession+Beautify.swift`.
    enum FaceDetection: Equatable {
        case pending
        case done(count: Int)
    }
    private(set) var faceDetection = FaceDetection.pending
    private(set) var faces: [FaceLandmarks] = []
    var selectedFace = 0
    var eyeSide = EyeSide.both
    /// The Beautify tool open in the panel and each tool's chosen sub-tool.
    var beautifyTool = BeautifyTool.eyes
    var beautifySubTool: [BeautifyTool: BeautifySlider] = [.nose: .noseSize, .lips: .lipsSize, .face: .faceWidth, .retouch: .smooth]
    /// Faces whose landmarks failed `LandmarkCheck` (rules broken, by face index).
    private(set) var faceChecks: [Int: [LandmarkCheck.Rule]] = [:]
    /// Detection time of this photo (DEBUG readout, timings).
    private(set) var detectionMs: Double?
    /// Bumped when undo/redo changed Beautify: the editor switches to the Beautify tab.
    private(set) var beautifyFocus = 0
    #if DEBUG
    /// DEBUG: draw the detected landmarks over the photo (`-showLandmarks`).
    var showsLandmarks = DebugLaunch.flag("showLandmarks")
    #endif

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
        await detectFaces()
    }

    /// Vision on a ~1024px upright copy, off the main thread; the faces go on the photo (every render uses them).
    func detectFaces() async {
        guard faceDetection == .pending else { return }
        let photo = photo
        var result = await Task.detached(priority: .userInitiated) { FaceDetector.detect(photo: photo) }.value
        #if DEBUG
        // `-landmarks <json>`: faces detected on the Mac (tools/beautify_landmarks.swift) instead of the simulator's
        // unreliable Vision landmarks.
        if let path = DebugLaunch.value(for: "landmarks"), let data = FileManager.default.contents(atPath: path),
           let faces = try? JSONDecoder().decode([FaceLandmarks].self, from: data) {
            result = FaceDetector.Result(faces: faces, milliseconds: result.milliseconds)
        }
        #endif
        guard !isReleased else { return }
        photo.faces = result.faces
        faces = result.faces
        faceChecks = LandmarkCheck.run(result.faces, size: photo.pixelSize)
        detectionMs = result.milliseconds
        selectedFace = 0
        faceDetection = .done(count: result.faces.count)
        // Retouch masks + skin colour, ready before the first slider move (cached on the photo).
        if !result.faces.isEmpty { Task.detached(priority: .utility) { _ = photo.retouchFaces() } }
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
        focusChangedBeautify(from: state, to: previous)
        apply(previous)
    }

    func redo() {
        commit()
        guard let next = history.redo(from: state) else { return }
        focusChangedAdjustment(from: state, to: next)
        focusChangedBeautify(from: state, to: next)
        apply(next)
    }

    /// Beautify changed: show it, on the face that changed.
    private func focusChangedBeautify(from current: EditState, to next: EditState) {
        guard current.beautify != next.beautify else { return }
        let changed = Set(current.beautify.faces.keys).union(next.beautify.faces.keys)
            .filter { current.beautify[face: $0] != next.beautify[face: $0] }
        if let face = changed.min(), faces.indices.contains(face) {
            selectedFace = face
            let before = current.beautify[face: face], after = next.beautify[face: face]
            if let slider = BeautifySlider.allCases.first(where: { before[$0] != after[$0] }) {
                beautifyTool = before.preset != after.preset && (after.preset ?? .none) != .none ? .presets : slider.tool
                if slider.tool != .eyes { beautifySubTool[slider.tool] = slider }
            }
        }
        beautifyFocus += 1
    }

    // MARK: Beautify (state changes; see EditSession+Beautify.swift)

    /// Live change of the Beautify settings (renders, no undo step).
    func updateBeautify(_ change: (inout BeautifyState) -> Void) {
        var next = state.beautify
        change(&next)
        guard next != state.beautify else { return }
        state.beautify = next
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

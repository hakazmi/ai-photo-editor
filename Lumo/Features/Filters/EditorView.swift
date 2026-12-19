import SwiftUI

/// The photo editor (pushed full screen; tab bar hidden): back / undo / redo / Save (compare left of Undo), the photo
/// (press to compare, zoom), the current tool's panel, and the Filters | Adjust | Beautify switch.
struct EditorView: View {
    enum Tool: String, Hashable {
        case filters, adjust, beautify
    }

    @Environment(AppRouter.self) private var router
    @Environment(\.openURL) private var openURL

    @State private var session: EditSession
    @State private var tool: Tool = Self.initialTool
    @State private var isHolding = false
    @State private var isSaving = false
    @State private var isShowingDiscard = false
    @State private var toast: ToastMessage?
    @State private var savedCount = 0

    private let forceHold = DebugLaunch.flag("holdCompare")

    init(photo: FilterPhoto) {
        _session = State(initialValue: EditSession(photo: photo))
    }

    /// DEBUG: `-tab filters|adjust|beautify`; `-tool <adjust tool>` (e.g. `-tool exposure`) opens Adjust on that tool.
    private static var initialTool: Tool {
        if let tab = DebugLaunch.value(for: "tab").flatMap(Tool.init(rawValue:)) { return tab }
        if let value = DebugLaunch.value(for: "tool") {
            if let tab = Tool(rawValue: value) { return tab }
            if AdjustTool.named(value) != nil { return .adjust }
        }
        return .filters
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
                .padding(.horizontal, LumoSpacing.cardMargin)
                .padding(.top, Self.topPadding)
            EditorPhotoArea(
                compositor: session.compositor,
                state: session.state,
                showOriginal: isHolding || forceHold || !session.state.isEdited,
                isHolding: $isHolding,
                forceHold: forceHold,
                faces: tool == .beautify ? session.faces : [],
                selectedFace: session.selectedFace,
                showsFaceMarkers: tool == .beautify,
                showsLandmarks: showsLandmarks,
                showsLandmarkWarning: showsLandmarkWarning,
                onSelectFace: { session.selectedFace = $0 }
            )
            .padding(.horizontal, LumoSpacing.photoMargin)
            .padding(.top, Self.photoGap)
            toolPanel
                .frame(height: EditorFilterPanel.height)
            GlassSegmented(options: [
                SegmentOption(value: Tool.filters, title: "Filters"),
                SegmentOption(value: Tool.adjust, title: "Adjust"),
                SegmentOption(value: Tool.beautify, title: "Beautify"),
            ], selection: $tool, height: Self.switchHeight)
            .padding(.horizontal, LumoSpacing.cardMargin)
            .padding(.top, 8)
            .padding(.bottom, 8)
            .accessibilityIdentifier("editor.tools")
        }
        .background(LumoColor.background.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .lumoToast($toast)
        .sheet(isPresented: $isShowingDiscard) {
            DiscardEditsSheet(onDiscard: discard, onKeepEditing: { isShowingDiscard = false })
        }
        .sensoryFeedback(.success, trigger: savedCount)
        .sensoryFeedback(.impact(weight: .light), trigger: isHolding) { _, comparing in comparing }
        .task { await start() }
        .onChange(of: session.hasEdits, initial: true) { _, hasEdits in SwipeBack.isBlocked = hasEdits }
        // Undo/redo of an adjustment shows it: Adjust tab, that tool selected (the session selected it).
        .onChange(of: session.adjustFocus) { _, focus in
            if focus != nil { tool = .adjust }
        }
        // Undo/redo of a Beautify change shows Beautify (on the face that changed).
        .onChange(of: session.beautifyFocus) { _, _ in tool = .beautify }
        .onDisappear {
            SwipeBack.isBlocked = false
            session.release()
        }
    }

    // MARK: Pieces

    /// Layout budget (the photo takes the rest): top bar 8 + 40, a 4pt gap, panel 168, switch 8 + 40 + 8.
    static let topPadding: CGFloat = 8
    static let barButton: CGFloat = 40
    static let photoGap: CGFloat = 4
    static let switchHeight: CGFloat = 40

    private var topBar: some View {
        HStack(spacing: 8) {
            GlassIconButton(systemImage: "chevron.left", accessibilityLabel: "Back", size: Self.barButton) { back() }
                .accessibilityIdentifier("editor.back")
            Spacer()
            CompareIconButton(isHolding: $isHolding, forced: forceHold)
            GlassIconButton(systemImage: "arrow.uturn.backward", accessibilityLabel: "Undo",
                            size: Self.barButton) { session.undo() }
                .disabled(!session.canUndo)
                .opacity(session.canUndo ? 1 : 0.35)
                .accessibilityIdentifier("editor.undo")
            GlassIconButton(systemImage: "arrow.uturn.forward", accessibilityLabel: "Redo",
                            size: Self.barButton) { session.redo() }
                .disabled(!session.canRedo)
                .opacity(session.canRedo ? 1 : 0.35)
                .accessibilityIdentifier("editor.redo")
            WhiteButton(title: "Save", fullWidth: false, height: 36, isLoading: isSaving) { save() }
                .disabled(session.original == nil)
                .accessibilityIdentifier("editor.save")
                .accessibilityLabel(isSaving ? "Saving" : "Save")
        }
        .frame(height: Self.barButton)
    }

    @ViewBuilder
    private var toolPanel: some View {
        switch tool {
        case .filters:
            EditorFilterPanel(session: session, toast: $toast)
        case .adjust:
            AdjustPanel(session: session)
        case .beautify:
            BeautifyPanel(session: session)
        }
    }

    /// DEBUG: the selected face failed `LandmarkCheck` (a red "Landmarks?" badge on the photo).
    private var showsLandmarkWarning: Bool {
        #if DEBUG
        tool == .beautify && session.selectedFaceLooksWrong
        #else
        false
        #endif
    }

    private var showsLandmarks: Bool {
        #if DEBUG
        tool == .beautify && session.showsLandmarks
        #else
        false
        #endif
    }

    // MARK: Actions

    private func start() async {
        if let id = DebugLaunch.value(for: "filter"), let filter = session.catalog.filter(id: id) {
            session.select(filter)
        } else if DebugLaunch.flag("discardSheet"), let first = session.catalog.filters.first {
            session.select(first)
        }
        if let tool = DebugLaunch.value(for: "tool").flatMap(AdjustTool.named) { session.selectedAdjustTool = tool }
        if let seeded = DebugLaunch.value(for: "adjust").map(AdjustTool.parse), !seeded.isEmpty {
            session.applyAdjustments(seeded)
        }
        await session.load()
        // DEBUG Beautify seeds (after face detection): `-face <n>` (1-based), `-eyeSide left|right`, `-eyes <value>`,
        // `-beautify noseSize=50,chin=-30`, `-preset glam`, `-beautifyTool nose`, `-subTool noseWidth`.
        if let face = DebugLaunch.value(for: "face").flatMap(Int.init), session.faces.indices.contains(face - 1) {
            session.selectedFace = face - 1
        }
        if let side = DebugLaunch.value(for: "eyeSide").flatMap(EyeSide.init(rawValue:)) { session.eyeSide = side }
        if let eyes = DebugLaunch.value(for: "eyes").flatMap(Int.init) { session.applyEyeSize(eyes) }
        if let preset = DebugLaunch.value(for: "preset").flatMap(BeautifyPreset.init(rawValue:)) {
            session.applyPreset(preset)
            session.beautifyTool = .presets
        }
        if let list = DebugLaunch.value(for: "beautify") {
            let values = list.split(separator: ",").reduce(into: [BeautifySlider: Int]()) { result, pair in
                let parts = pair.split(separator: "=")
                if parts.count == 2, let slider = BeautifySlider(rawValue: String(parts[0])), let value = Int(parts[1]) {
                    result[slider] = value
                }
            }
            session.applyBeautify(values)
            if let first = values.keys.first(where: { $0.tool != .eyes }) {
                session.beautifyTool = first.tool
                session.beautifySubTool[first.tool] = first
            }
        }
        if let name = DebugLaunch.value(for: "beautifyTool"), let tool = BeautifyTool(rawValue: name) { session.beautifyTool = tool }
        if let name = DebugLaunch.value(for: "subTool"), let slider = BeautifySlider(rawValue: name), slider.tool != .eyes {
            session.beautifyTool = slider.tool
            session.beautifySubTool[slider.tool] = slider
        }
        if DebugLaunch.flag("discardSheet") { isShowingDiscard = true }
    }

    private func back() {
        if session.hasEdits {
            isShowingDiscard = true
        } else {
            router.pop()
        }
    }

    private func discard() {
        isShowingDiscard = false
        Task {
            try? await Task.sleep(for: .milliseconds(250))
            router.pop()
        }
    }

    private func save() {
        guard !isSaving else { return }
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                let result = try await session.export()
                let outcome = await PhotoSaver.save(fileURL: result.url)
                try? FileManager.default.removeItem(at: result.url)
                show(outcome)
            } catch {
                toast = ToastMessage(text: "Couldn't save. Try again.", systemImage: "exclamationmark.triangle")
            }
        }
    }

    private func show(_ outcome: PhotoSaver.Outcome) {
        switch outcome {
        case .saved:
            savedCount += 1
            toast = ToastMessage(text: "Saved to Photos", systemImage: "checkmark.circle.fill")
        case .denied:
            toast = ToastMessage(text: "Allow Photos access to save", systemImage: "photo.badge.exclamationmark",
                                 actionTitle: "Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
        case .failed:
            toast = ToastMessage(text: "Couldn't save. Try again.", systemImage: "exclamationmark.triangle")
        }
    }
}

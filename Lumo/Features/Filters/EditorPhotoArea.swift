import SwiftUI

/// The photo being edited, edge to edge (no canvas): fitted inside the area (aspect preserved, centred), corner
/// radius 20 on the visible photo, pinch to zoom (≤ 3×) and pan, double-tap to reset. Press and hold anywhere on
/// the photo (0.15 s) shows the original until release; moving > 10pt or pinching cancels it. A glass "Original"
/// label sits at the photo's top centre while comparing. Drawn with Metal (`MetalPhotoView`) at the area's pixel size.
struct EditorPhotoArea: View {
    /// Nil until the working image is ready (a spinner shows).
    let compositor: PreviewCompositor?
    let state: EditState
    /// The untouched photo (comparing, or nothing applied).
    let showOriginal: Bool
    /// Comparing (press on the photo or the top-bar compare button).
    @Binding var isHolding: Bool
    var forceHold = false
    /// Beautify: face markers (several faces) and the DEBUG landmark overlay, drawn over the photo.
    var faces: [FaceLandmarks] = []
    var selectedFace = 0
    var showsFaceMarkers = false
    var showsLandmarks = false
    /// DEBUG: the face's landmarks failed the self-check.
    var showsLandmarkWarning = false
    var onSelectFace: (Int) -> Void = { _ in }

    @State private var scale: CGFloat = Self.launchZoom
    @State private var lastScale: CGFloat = Self.launchZoom
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero
    @State private var press = ComparePress()

    static let maxZoom: CGFloat = 3

    /// DEBUG `-zoom <1…3>`: opens zoomed in (centred).
    private static var launchZoom: CGFloat {
        DebugLaunch.value(for: "zoom").flatMap(Double.init).map { min(max(CGFloat($0), 1), maxZoom) } ?? 1
    }

    var body: some View {
        GeometryReader { geo in
            let fitted = fittedSize(in: geo.size)
            let visible = visibleRect(fitted: fitted, container: geo.size)
            ZStack {
                if let compositor {
                    MetalPhotoView(compositor: compositor, state: state, showOriginal: showOriginal,
                                   fitted: fitted, zoom: scale, offset: offset)
                        .mask(alignment: .topLeading) {
                            RoundedRectangle(cornerRadius: LumoRadius.editorPhoto, style: .continuous)
                                .frame(width: visible.width, height: visible.height)
                                .offset(x: visible.minX, y: visible.minY)
                        }
                        .accessibilityElement()
                        .accessibilityLabel("Photo")
                        .accessibilityHint("Press and hold to see the original")
                        .accessibilityAddTraits(.isImage)
                } else {
                    ProgressView().tint(LumoColor.textSecondary)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(magnify(fitted: fitted, container: geo.size))
            .simultaneousGesture(pan(fitted: fitted, container: geo.size), including: scale > 1 ? .all : .none)
            .simultaneousGesture(compare)
            .onTapGesture(count: 2) { resetZoom() }
            .overlay(alignment: .topLeading) {
                if !faces.isEmpty, !isHolding, !forceHold, showsFaceMarkers || showsLandmarks {
                    FaceOverlay(faces: faces, photoRect: photoRect(fitted: fitted, container: geo.size),
                                selectedFace: selectedFace, showsMarkers: showsFaceMarkers,
                                showsLandmarks: showsLandmarks, onSelect: onSelectFace)
                        .mask(alignment: .topLeading) {
                            Rectangle().frame(width: visible.width, height: visible.height).offset(x: visible.minX, y: visible.minY)
                        }
                }
            }
            .overlay(alignment: .topLeading) {
                if showsLandmarkWarning, !isHolding {
                    Text("Landmarks?")
                        .lumoStyle(.captionStrong)
                        .foregroundStyle(LumoColor.textPrimary)
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                        .background(Capsule().fill(LumoColor.destructive))
                        .offset(x: visible.minX + 12, y: visible.minY + 12)
                        .accessibilityLabel("Debug: face landmarks look wrong")
                        .accessibilityIdentifier("beautify.landmarkWarning")
                }
            }
            .overlay(alignment: .topLeading) {
                if isHolding || forceHold {
                    OriginalLabel()
                        .frame(width: visible.width)
                        .offset(x: visible.minX, y: visible.minY + 12)
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.12), value: isHolding)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("editor.photo")
    }

    // MARK: Geometry

    private func fittedSize(in container: CGSize) -> CGSize {
        guard let size = compositor?.photo.pixelSize, size.width > 0, size.height > 0 else { return container }
        let aspect = size.width / size.height
        return container.width / container.height > aspect
            ? CGSize(width: container.height * aspect, height: container.height)
            : CGSize(width: container.width, height: container.width / aspect)
    }

    /// The whole photo as drawn (zoom + pan), unclipped.
    private func photoRect(fitted: CGSize, container: CGSize) -> CGRect {
        let size = CGSize(width: fitted.width * scale, height: fitted.height * scale)
        return CGRect(x: (container.width - size.width) / 2 + offset.width,
                      y: (container.height - size.height) / 2 + offset.height,
                      width: size.width, height: size.height)
    }

    /// The photo as drawn (zoom + pan), clipped to the area: the rounded mask and the label follow it.
    private func visibleRect(fitted: CGSize, container: CGSize) -> CGRect {
        let photo = photoRect(fitted: fitted, container: container)
        let clipped = photo.intersection(CGRect(origin: .zero, size: container))
        return clipped.isNull ? .zero : clipped
    }

    // MARK: Gestures

    private func magnify(fitted: CGSize, container: CGSize) -> some Gesture {
        MagnifyGesture()
            .onChanged { value in
                cancelCompare()   // a pinch is never a compare
                scale = min(max(lastScale * value.magnification, 1), Self.maxZoom)
                offset = clamped(offset, fitted: fitted, container: container)
            }
            .onEnded { _ in
                lastScale = scale
                if scale <= 1.01 { resetZoom() } else { lastOffset = offset }
            }
    }

    private func pan(fitted: CGSize, container: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                let proposed = CGSize(width: lastOffset.width + value.translation.width,
                                      height: lastOffset.height + value.translation.height)
                offset = clamped(proposed, fitted: fitted, container: container)
            }
            .onEnded { _ in lastOffset = offset }
    }

    /// Press and hold (0.15 s, finger still within 10pt) shows the original; release restores the edit.
    private var compare: some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if press.isActive {
                    if hypot(value.translation.width, value.translation.height) > ComparePress.slop { cancelCompare() }
                    return
                }
                guard !press.isCancelled else { return }
                press.isActive = true
                press.timer = Task { @MainActor in
                    try? await Task.sleep(for: .seconds(ComparePress.delay))
                    guard !Task.isCancelled, press.isActive else { return }
                    isHolding = true
                }
            }
            .onEnded { _ in
                press.timer?.cancel()
                press = ComparePress()
                releaseCompare()
            }
    }

    private func cancelCompare() {
        press.timer?.cancel()
        press.isActive = false
        press.isCancelled = true   // until the finger lifts
        if isHolding { isHolding = false }
    }

    /// DEBUG `-peekHold <s>` keeps the original showing that long after release (UI-test aid).
    private func releaseCompare() {
        guard isHolding else { return }
        if let hold = DebugLaunch.peekHold {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(hold))
                isHolding = false
            }
        } else {
            isHolding = false
        }
    }

    /// Keeps the zoomed photo covering the area where it can (no panning past its edges).
    private func clamped(_ proposed: CGSize, fitted: CGSize, container: CGSize) -> CGSize {
        let maxX = max((fitted.width * scale - container.width) / 2, 0)
        let maxY = max((fitted.height * scale - container.height) / 2, 0)
        return CGSize(width: min(max(proposed.width, -maxX), maxX), height: min(max(proposed.height, -maxY), maxY))
    }

    private func resetZoom() {
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
            scale = 1
            offset = .zero
        }
        lastScale = 1
        lastOffset = .zero
    }
}

/// One press on the photo: waiting for the hold delay, or cancelled (moved / pinched) until the finger lifts.
private struct ComparePress {
    static let delay = 0.15
    static let slop: CGFloat = 10

    var isActive = false
    var isCancelled = false
    var timer: Task<Void, Never>?
}

/// Small glass "Original" label shown at the photo's top centre while comparing.
struct OriginalLabel: View {
    var body: some View {
        Text("Original")
            .lumoStyle(.captionStrong)
            .foregroundStyle(LumoColor.textPrimary)
            .padding(.horizontal, 12)
            .frame(height: 28)
            .glassBackground(cornerRadius: LumoRadius.pill)
            .accessibilityLabel("Showing original")
            .accessibilityIdentifier("editor.originalLabel")
    }
}

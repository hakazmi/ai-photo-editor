import SwiftUI

/// Drawn over the editor photo in the Beautify tab: tappable markers to pick the face being edited (only when there
/// are several), and in DEBUG builds the detected landmarks with each eye's centre and effect radius.
/// `photoRect` is the whole photo as drawn (zoom + pan), in the overlay's coordinates.
struct FaceOverlay: View {
    let faces: [FaceLandmarks]
    let photoRect: CGRect
    let selectedFace: Int
    let showsMarkers: Bool
    var showsLandmarks = false
    let onSelect: (Int) -> Void

    static let marker: CGFloat = 26

    var body: some View {
        ZStack(alignment: .topLeading) {
            #if DEBUG
            if showsLandmarks { landmarks }
            #endif
            if showsMarkers, faces.count > 1 {
                ForEach(faces.indices, id: \.self) { index in
                    marker(index)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// Above the face's box (inside the photo), centred.
    private func markerPoint(_ face: FaceLandmarks) -> CGPoint {
        let top = FaceLandmarks.viewPoint(CGPoint(x: face.bounds.midX, y: face.bounds.maxY), in: photoRect)
        return CGPoint(x: top.x, y: max(top.y - Self.marker / 2 - 4, photoRect.minY + Self.marker / 2 + 4))
    }

    private func marker(_ index: Int) -> some View {
        let selected = index == selectedFace
        let point = markerPoint(faces[index])
        return Button { onSelect(index) } label: {
            Text("\(index + 1)")
                .lumoStyle(.captionStrong)
                .foregroundStyle(selected ? LumoColor.inkOnIridescent : LumoColor.textPrimary)
                .frame(width: Self.marker, height: Self.marker)
                .background {
                    if selected { Circle().fill(LumoColor.iridescent) } else { Circle().fill(.clear).glassBackground(in: Circle()) }
                }
                .frame(width: LumoMetrics.minTapTarget, height: LumoMetrics.minTapTarget)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .position(point)
        .accessibilityLabel("Face \(index + 1)")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("beautify.face.\(index)")
    }

    #if DEBUG
    /// DEBUG only (system colours are fine for a debug overlay): every landmark, eye centres (red), radii (cyan).
    private var landmarks: some View {
        Canvas { context, _ in
            for (index, face) in faces.enumerated() {
                let tint: Color = index == selectedFace ? .green : .yellow
                for point in face.allPoints {
                    let p = FaceLandmarks.viewPoint(point, in: photoRect)
                    context.fill(Path(ellipseIn: CGRect(x: p.x - 1.5, y: p.y - 1.5, width: 3, height: 3)), with: .color(tint))
                }
                // Eye centres and effect radii, measured in the photo's own pixels then drawn at view scale.
                let pixelSize = CGSize(width: 1000, height: 1000 * photoRect.height / max(photoRect.width, 1))
                let k = photoRect.width / pixelSize.width
                for side in [FaceLandmarks.Side.left, .right] {
                    guard let eye = face.eye(side, in: pixelSize) else { continue }
                    let c = FaceLandmarks.viewPoint(CGPoint(x: eye.center.x / pixelSize.width, y: eye.center.y / pixelSize.height), in: photoRect)
                    let r = eye.width * BeautifyTuning.eyeRadiusToWidth * k
                    context.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)),
                                   with: .color(.cyan.opacity(0.8)), lineWidth: 1)
                    context.fill(Path(ellipseIn: CGRect(x: c.x - 3, y: c.y - 3, width: 6, height: 6)), with: .color(.red))
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
    #endif
}

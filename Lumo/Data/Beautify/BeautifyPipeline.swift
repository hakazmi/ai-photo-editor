import CoreImage
import Foundation

/// The faces Beautify renders with, and their Retouch data (same order; empty when no Retouch slider is on).
struct BeautifyFaces: Sendable {
    var faces: [FaceLandmarks] = []
    var retouch: [RetouchFace?] = []
}

/// A face's own axes in pixels of the image being rendered: origin between the eyes, `u` along the eye line (screen
/// left → right), `v` up the face — so every push and directional scale follows the head's tilt (roll).
struct FaceFrame {
    let origin: CGPoint
    let u: CGVector
    let v: CGVector
    let eyeDistance: CGFloat
    /// Face width W: the jaw contour's extent along `u` (else 2.2 × the eye distance).
    let width: CGFloat
    /// Face height H: the face box height.
    let height: CGFloat
    /// The centre line's offset along `u` (the median-line points; 0 = between the eyes).
    let midX: CGFloat
    let size: CGSize

    init?(_ face: FaceLandmarks, size: CGSize) {
        guard let left = face.eye(.left, in: size), let right = face.eye(.right, in: size) else { return nil }
        let dx = right.center.x - left.center.x, dy = right.center.y - left.center.y
        let distance = hypot(dx, dy)
        guard distance > 0 else { return nil }
        let o = CGPoint(x: (left.center.x + right.center.x) / 2, y: (left.center.y + right.center.y) / 2)
        let uu = CGVector(dx: dx / distance, dy: dy / distance), vv = CGVector(dx: -uu.dy, dy: uu.dx)
        self.size = size
        origin = o
        u = uu
        v = vv
        eyeDistance = distance
        height = face.bounds.height * size.height
        let contourX = face.faceContour.map { Self.local(FaceLandmarks.pixel($0, in: size), o, uu, vv).x }
        width = contourX.count >= 3 ? (contourX.max()! - contourX.min()!) : distance * 2.2
        let median = face.medianLine.map { Self.local(FaceLandmarks.pixel($0, in: size), o, uu, vv).x }
        midX = median.isEmpty ? 0 : median.reduce(0, +) / CGFloat(median.count)
    }

    /// Roll angle of the eye line (radians, counter-clockwise, Core Image axes).
    var roll: CGFloat { atan2(u.dy, u.dx) }

    private static func local(_ p: CGPoint, _ o: CGPoint, _ u: CGVector, _ v: CGVector) -> CGPoint {
        let d = CGVector(dx: p.x - o.x, dy: p.y - o.y)
        return CGPoint(x: d.dx * u.dx + d.dy * u.dy, y: d.dx * v.dx + d.dy * v.dy)
    }

    /// Normalised landmark → face-local (x along u, y along v, pixels).
    func local(_ normalised: CGPoint) -> CGPoint { Self.local(FaceLandmarks.pixel(normalised, in: size), origin, u, v) }

    func world(_ local: CGPoint) -> CGPoint {
        CGPoint(x: origin.x + local.x * u.dx + local.y * v.dx, y: origin.y + local.x * u.dy + local.y * v.dy)
    }

    func vector(_ x: CGFloat, _ y: CGFloat) -> CGVector {
        CGVector(dx: x * u.dx + y * v.dx, dy: x * u.dy + y * v.dy)
    }

    /// Extent along u and v of normalised points (local pixels).
    func extent(_ points: [CGPoint]) -> CGRect? {
        let l = points.map(local)
        guard let minX = l.map(\.x).min(), let maxX = l.map(\.x).max(), let minY = l.map(\.y).min(),
              let maxY = l.map(\.y).max() else { return nil }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}

/// Beautify as a Core Image graph: the photo's faces + `BeautifyState` → `WarpOp`s in the input's pixel space →
/// `LocalWarp`. Runs first, before the filter and Adjust (geometry, then colour). Pure: nothing renders here.
enum BeautifyPipeline {
    /// `input` is the whole upright photo at any size (extent from its origin); faces are normalised. Retouch first
    /// (original pixels, original landmarks), then the warps.
    static func apply(_ state: BeautifyState, faces: BeautifyFaces, to input: CIImage) -> CIImage {
        guard !state.isEmpty, !faces.faces.isEmpty else { return input }
        let retouched = RetouchPipeline.apply(state, faces: faces.faces, retouch: faces.retouch, to: input)
        return LocalWarp.apply(ops(for: state, faces: faces.faces, extent: input.extent), to: retouched)
    }

    /// Warps only (no Retouch masks).
    static func apply(_ state: BeautifyState, faces: [FaceLandmarks], to input: CIImage) -> CIImage {
        apply(state, faces: BeautifyFaces(faces: faces), to: input)
    }

    static func ops(for state: BeautifyState, faces: [FaceLandmarks], extent: CGRect) -> [WarpOp] {
        state.faces.sorted { $0.key < $1.key }.flatMap { index, settings -> [WarpOp] in
            guard faces.indices.contains(index) else { return [] }
            return ops(for: settings, face: faces[index], size: extent.size).map { op in
                var op = op
                op.center = CGPoint(x: op.center.x + extent.minX, y: op.center.y + extent.minY)
                return op
            }
        }
    }

    static func ops(for s: BeautifyState.Face, face: FaceLandmarks, size: CGSize) -> [WarpOp] {
        guard !s.isEmpty else { return [] }
        var ops: [WarpOp] = []
        // Eyes: scale round each eye.
        for (side, value) in [(FaceLandmarks.Side.left, s.leftEye), (.right, s.rightEye)] where value != 0 {
            guard let eye = face.eye(side, in: size), eye.width > 0 else { continue }
            ops.append(.scale(center: eye.center, radius: eye.width * BeautifyTuning.eyeRadiusToWidth,
                              strength: BeautifyTuning.eyeStrength(value)))
        }
        guard let frame = FaceFrame(face, size: size) else { return ops }
        ops += noseOps(s, face: face, frame: frame)
        ops += lipsOps(s, face: face, frame: frame)
        ops += faceShapeOps(s, face: face, frame: frame)
        return ops
    }

    // MARK: Nose and lips

    private static func noseOps(_ s: BeautifyState.Face, face: FaceLandmarks, frame: FaceFrame) -> [WarpOp] {
        guard s[.noseSize] != 0 || s[.noseWidth] != 0, let wings = frame.extent(face.nose), wings.width > 0,
              let all = FaceLandmarks.centroid(face.nose + face.noseCrest), let lower = FaceLandmarks.centroid(face.nose)
        else { return [] }
        let radius = wings.width * BeautifyTuning.noseRadiusToWidth
        let edge = 0.5 / BeautifyTuning.noseRadiusToWidth
        var ops: [WarpOp] = []
        if s[.noseSize] != 0 {
            ops.append(.scale(center: FaceLandmarks.pixel(all, in: frame.size), radius: radius,
                              strength: BeautifyTuning.scaleStrength(s[.noseSize], maxChange: BeautifyTuning.maxNoseSizeChange, edge: edge)))
        }
        if s[.noseWidth] != 0 {
            ops.append(.scale(center: FaceLandmarks.pixel(lower, in: frame.size), radius: radius,
                              strength: BeautifyTuning.scaleStrength(s[.noseWidth], maxChange: BeautifyTuning.maxNoseWidthChange, edge: edge),
                              along: frame.u))
        }
        return ops
    }

    private static func lipsOps(_ s: BeautifyState.Face, face: FaceLandmarks, frame: FaceFrame) -> [WarpOp] {
        guard s[.lipsSize] != 0 || s[.lipsPlump] != 0, let lips = frame.extent(face.outerLips), lips.width > 0,
              let center = FaceLandmarks.centroid(face.outerLips) else { return [] }
        let c = FaceLandmarks.pixel(center, in: frame.size)
        let radius = lips.width * BeautifyTuning.lipsRadiusToWidth
        var ops: [WarpOp] = []
        if s[.lipsSize] != 0 {
            ops.append(.scale(center: c, radius: radius, strength: BeautifyTuning.scaleStrength(
                s[.lipsSize], maxChange: BeautifyTuning.maxLipsSizeChange, edge: 0.5 / BeautifyTuning.lipsRadiusToWidth)))
        }
        if s[.lipsPlump] != 0 {
            // The lip edges (half the lips' height from the centre) move by ±15%, vertically in the face's frame.
            ops.append(.scale(center: c, radius: radius, strength: BeautifyTuning.scaleStrength(
                s[.lipsPlump], maxChange: BeautifyTuning.maxLipsPlumpChange, edge: lips.height / 2 / radius), along: frame.v))
        }
        return ops
    }

    // MARK: Face shape

    /// Slim, V-shape and Jawline push contour anchors toward the centre line (one push per anchor, the tools' amounts
    /// added and capped); Chin pushes the chin along the face's vertical axis.
    static func faceShapeOps(_ s: BeautifyState.Face, face: FaceLandmarks, frame: FaceFrame) -> [WarpOp] {
        let slim = CGFloat(s[.faceWidth]) / 100, vShape = CGFloat(s[.vShape]) / 100
        let jaw = CGFloat(s[.jawline]) / 100, chin = CGFloat(s[.chin]) / 100
        guard slim != 0 || vShape != 0 || jaw != 0 || chin != 0, face.faceContour.count >= 3 else { return [] }
        let W = frame.width
        let contour = face.faceContour.map(frame.local)
        guard let chinPoint = contour.min(by: { $0.y < $1.y }), chinPoint.y < 0 else { return [] }
        let chinY = chinPoint.y
        let mouthY = FaceLandmarks.centroid(face.outerLips).map { frame.local($0).y } ?? chinY * 0.6
        var ops: [WarpOp] = []

        if slim != 0 || vShape != 0 || jaw != 0 {
            let radius = W * BeautifyTuning.contourRadiusToFaceWidth
            let anchors = resample(contour, spacing: radius * BeautifyTuning.contourAnchorSpacing)
            let jawY = mouthY - 0.25 * (mouthY - chinY)
            let jawCorners: Set<Int> = Set([-1.0, 1.0].compactMap { side -> Int? in
                anchors.indices.filter { (anchors[$0].x - frame.midX) * side > 0.2 * W }
                    .min { abs(anchors[$0].y - jawY) < abs(anchors[$1].y - jawY) }
            })
            var targets: [CGFloat] = anchors.enumerated().map { index, a in
                let x = a.x - frame.midX, inward: CGFloat = x > 0 ? -1 : 1
                let side = min(abs(x) / (W / 2), 1)
                // Slim: none at the temples / eye line, full from the cheeks down (fading toward the chin's centre).
                let lower = smoothstep((-a.y - 0.15 * -chinY) / (0.30 * -chinY))
                var t = inward * BeautifyTuning.maxFaceWidthPush * W * slim * lower * side
                // V-shape: the lower jaw, stronger toward the chin.
                let depth = smoothstep((mouthY - a.y) / max(mouthY - chinY, 1))
                t += inward * BeautifyTuning.maxVShapePush * W * vShape * depth * min(1, abs(x) / (0.12 * W))
                // Jawline: only the jaw corners.
                if jawCorners.contains(index) { t += inward * BeautifyTuning.maxJawlinePush * W * jaw }
                let cap = BeautifyTuning.maxPushToRadius * radius
                return min(max(t, -cap), cap)
            }
            // Neighbouring pushes overlap: divide each by how much its neighbours add at its own anchor, so the
            // contour moves by about the target (not 2–3× it).
            targets = anchors.indices.map { j in
                let overlap = anchors.reduce(0) { $0 + LocalWarp.falloff(hypot($1.x - anchors[j].x, $1.y - anchors[j].y) / radius) }
                return targets[j] / max(overlap, 1)
            }
            for (a, t) in zip(anchors, targets) where abs(t) > 0.05 {
                ops.append(.push(center: frame.world(a), radius: radius, by: frame.vector(t, 0)))
            }
        }
        if chin != 0 {
            // Positive = longer: the chin's content moves down the face (−v).
            let radius = W * BeautifyTuning.chinRadiusToFaceWidth
            let amount = min(BeautifyTuning.maxChinPush * frame.height * abs(chin), BeautifyTuning.maxPushToRadius * radius)
            ops.append(.push(center: frame.world(chinPoint), radius: radius, by: frame.vector(0, -amount * (chin > 0 ? 1 : -1))))
        }
        return ops
    }

    /// Points every `spacing` along the polyline (ends included).
    static func resample(_ points: [CGPoint], spacing: CGFloat) -> [CGPoint] {
        guard points.count > 1, spacing > 0 else { return points }
        var out = [points[0]]
        var carried: CGFloat = 0
        for (a, b) in zip(points, points.dropFirst()) {
            let length = hypot(b.x - a.x, b.y - a.y)
            var at = spacing - carried
            while at <= length {
                let f = at / length
                out.append(CGPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f))
                at += spacing
            }
            carried = length - (at - spacing)
        }
        if let last = points.last, let end = out.last, hypot(last.x - end.x, last.y - end.y) > spacing * 0.3 { out.append(last) }
        return out
    }

    static func smoothstep(_ x: CGFloat) -> CGFloat {
        let t = min(max(x, 0), 1)
        return t * t * (3 - 2 * t)
    }
}

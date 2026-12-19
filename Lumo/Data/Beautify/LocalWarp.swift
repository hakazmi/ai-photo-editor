import CoreImage
import Foundation
import os

/// One local geometric change, in the pixel coordinates of the image it is applied to (Core Image: y up).
/// Later Beautify tools add kinds here and in `LocalWarp.metal` (the encoding already has room: `kind` + 4 params).
struct WarpOp: Hashable, Sendable {
    enum Kind: Float, Sendable {
        /// Bulge (strength > 0) / pinch (< 0) about `center`: sample = c + (p − c)·(1 − strength·w).
        case scale = 0
        /// Push: the content round `center` moves by `vector` (fading out to the radius).
        case translate = 1
        /// Scale along `axis` only (a unit vector): width-only / height-only changes.
        case directionalScale = 2
    }

    var kind: Kind
    var center: CGPoint
    var radius: CGFloat
    var strength: CGFloat = 0
    var vector: CGVector = .zero
    /// Unit axis of a directional scale.
    var axis: CGVector = .zero

    static func scale(center: CGPoint, radius: CGFloat, strength: CGFloat) -> WarpOp {
        WarpOp(kind: .scale, center: center, radius: radius, strength: strength)
    }

    static func push(center: CGPoint, radius: CGFloat, by vector: CGVector) -> WarpOp {
        WarpOp(kind: .translate, center: center, radius: radius, vector: vector)
    }

    static func scale(center: CGPoint, radius: CGFloat, strength: CGFloat, along axis: CGVector) -> WarpOp {
        let length = max(hypot(axis.dx, axis.dy), .ulpOfOne)
        return WarpOp(kind: .directionalScale, center: center, radius: radius, strength: strength,
                      axis: CGVector(dx: axis.dx / length, dy: axis.dy / length))
    }

    /// No visible change (skipped entirely, so the image stays bit-identical).
    var isIdentity: Bool {
        radius <= 0 || (kind == .translate ? vector == .zero : strength == 0)
    }

    /// The furthest any pixel is sampled from its own position (ROI margin).
    var reach: CGFloat {
        switch kind {
        case .scale, .directionalScale: radius * abs(strength) * 0.29 + 2   // max of t·(1 − t²)² is ≈ 0.286
        case .translate: hypot(vector.dx, vector.dy) + 2
        }
    }

    var kernelArguments: [CIVector] {
        let b: CIVector = switch kind {
        case .scale: CIVector(x: strength, y: 0, z: 0, w: 0)
        case .translate: CIVector(x: vector.dx, y: vector.dy, z: 0, w: 0)
        case .directionalScale: CIVector(x: strength, y: 0, z: axis.dx, w: axis.dy)
        }
        return [CIVector(x: center.x, y: center.y, z: radius, w: CGFloat(kind.rawValue)), b]
    }
}

/// Applies `WarpOp`s with the Core Image warp kernel in `LocalWarp.metal` (16 per pass, as many passes as needed;
/// one resample per pass, and only inside the ops' radii — everywhere else each pixel samples itself exactly).
/// Pure graph building: nothing renders here. The same maths runs on the CPU in `sourcePoint` (tests).
enum LocalWarp {
    static let opsPerPass = 16
    private static let log = Logger(subsystem: "com.syarix.lumo", category: "Beautify")

    static let kernel: CIWarpKernel? = {
        do {
            guard let url = Bundle.main.url(forResource: "default", withExtension: "metallib") else {
                log.error("LocalWarp: default.metallib missing")
                return nil
            }
            return try CIWarpKernel(functionName: "lumoLocalWarp", fromMetalLibraryData: Data(contentsOf: url))
        } catch {
            log.error("LocalWarp: kernel failed to load")
            return nil
        }
    }()

    /// `ops` applied to `image` (edge pixels clamped, cropped back to its extent). No ops with an effect: `image`
    /// itself, untouched.
    static func apply(_ ops: [WarpOp], to image: CIImage) -> CIImage {
        let active = ops.filter { !$0.isIdentity }
        guard !active.isEmpty, let kernel else { return image }
        let extent = image.extent
        var output = image
        for start in stride(from: 0, to: active.count, by: opsPerPass) {
            let pass = Array(active[start..<min(start + opsPerPass, active.count)])
            var arguments = pass.flatMap(\.kernelArguments)
            while arguments.count < opsPerPass * 2 { arguments.append(CIVector(x: 0, y: 0, z: 0, w: 0)) }
            let reach = pass.map(\.reach).max() ?? 0
            let warped = kernel.apply(extent: extent, roiCallback: { _, rect in rect.insetBy(dx: -reach, dy: -reach) },
                                      image: output.clampedToExtent(), arguments: arguments)
            output = warped?.cropped(to: extent) ?? output
        }
        return output
    }

    // MARK: Maths (shared with the kernel)

    /// w(t) = (1 − t²)² inside the radius, 0 outside.
    static func falloff(_ t: CGFloat) -> CGFloat {
        let u = min(max(1 - t * t, 0), 1)
        return u * u
    }

    /// Where the destination point `p` samples the source (CPU twin of `apply`: passes of `opsPerPass` ops chain, the
    /// last pass sampling the one before it).
    static func sourcePoint(for p: CGPoint, ops: [WarpOp]) -> CGPoint {
        let active = ops.filter { !$0.isIdentity }
        let passes = stride(from: 0, to: active.count, by: opsPerPass).map { Array(active[$0..<min($0 + opsPerPass, active.count)]) }
        return passes.reversed().reduce(p) { q, pass in passSourcePoint(for: q, ops: pass) }
    }

    /// One pass (`lumoLocalWarp`): every op's offset measured at the same destination point, summed.
    static func passSourcePoint(for p: CGPoint, ops: [WarpOp]) -> CGPoint {
        var q = p
        for op in ops where !op.isIdentity {
            let d = CGVector(dx: p.x - op.center.x, dy: p.y - op.center.y)
            let t = hypot(d.dx, d.dy) / op.radius
            guard t < 1 else { continue }
            let w = falloff(t)
            switch op.kind {
            case .scale:
                q.x -= d.dx * op.strength * w
                q.y -= d.dy * op.strength * w
            case .translate:
                q.x -= op.vector.dx * w
                q.y -= op.vector.dy * w
            case .directionalScale:
                let along = (d.dx * op.axis.dx + d.dy * op.axis.dy) * op.strength * w
                q.x -= op.axis.dx * along
                q.y -= op.axis.dy * along
            }
        }
        return q
    }
}

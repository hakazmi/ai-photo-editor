import CoreGraphics
import Foundation
import os

/// Sanity check of one face's landmarks (the iOS 26 simulator's Vision returns scrambled points; a device could too).
/// Rules, in the face's own frame (so a tilted head passes): both eyes inside the face box, the eyes clearly apart
/// (≥ 25% of the face width), the nose between the eyes and the mouth, the mouth below the nose, the jaw contour
/// round the lower face. DEBUG: a red "Landmarks?" badge on the photo; Release: Beautify is off for that face
/// ("Couldn't map this face. Try another photo.").
enum LandmarkCheck {
    enum Rule: String, CaseIterable, Sendable {
        case missingPoints = "nose, lips or jaw points missing"
        case eyesInsideFace = "eyes outside the face box"
        case eyesApart = "eyes too close together"
        case noseBetweenEyesAndMouth = "nose not between the eyes and the mouth"
        case mouthBelowNose = "mouth not below the nose"
        case jawAroundLowerFace = "jaw contour not round the lower face"
    }

    static let minEyeDistanceToFaceWidth: CGFloat = 0.25
    private static let log = Logger(subsystem: "com.syarix.lumo", category: "Beautify")

    /// The rules `face` breaks (empty = it looks right), measured on an image of `size` (the photo's aspect).
    static func failures(_ face: FaceLandmarks, size: CGSize) -> [Rule] {
        guard !face.nose.isEmpty, !face.outerLips.isEmpty, face.faceContour.count >= 5,
              let left = face.eye(.left, in: size), let right = face.eye(.right, in: size) else { return [.missingPoints] }
        var failed: [Rule] = []
        let box = CGRect(x: face.bounds.minX * size.width, y: face.bounds.minY * size.height,
                         width: face.bounds.width * size.width, height: face.bounds.height * size.height)
        let slack = box.insetBy(dx: -0.1 * box.width, dy: -0.1 * box.height)
        if !slack.contains(left.center) || !slack.contains(right.center) { failed.append(.eyesInsideFace) }
        let eyeDistance = hypot(right.center.x - left.center.x, right.center.y - left.center.y)
        if eyeDistance < minEyeDistanceToFaceWidth * box.width { failed.append(.eyesApart) }
        guard let frame = FaceFrame(face, size: size), let noseC = FaceLandmarks.centroid(face.nose),
              let mouthC = FaceLandmarks.centroid(face.outerLips) else { return failed + [.missingPoints] }
        let nose = frame.local(noseC), mouth = frame.local(mouthC)
        if !(nose.y < 0 && nose.y > mouth.y && abs(nose.x - frame.midX) < eyeDistance) { failed.append(.noseBetweenEyesAndMouth) }
        if !(mouth.y < nose.y) { failed.append(.mouthBelowNose) }
        let contour = face.faceContour.map(frame.local)
        let below = contour.filter { $0.y < 0.1 * eyeDistance }.count
        let xs = contour.map(\.x), lowest = contour.map(\.y).min() ?? 0
        if Double(below) < 0.8 * Double(contour.count) || (xs.max()! - xs.min()!) < eyeDistance || lowest > mouth.y {
            failed.append(.jawAroundLowerFace)
        }
        return failed
    }

    /// Checks every face, logs the failures ("Beautify: landmarks look wrong") and returns them by face index.
    static func run(_ faces: [FaceLandmarks], size: CGSize) -> [Int: [Rule]] {
        var result: [Int: [Rule]] = [:]
        for (index, face) in faces.enumerated() {
            let failed = failures(face, size: size)
            guard !failed.isEmpty else { continue }
            result[index] = failed
            let rules = failed.map(\.rawValue).joined(separator: "; ")
            log.error("Beautify: landmarks look wrong (face \(index + 1, privacy: .public)): \(rules, privacy: .public)")
        }
        return result
    }
}

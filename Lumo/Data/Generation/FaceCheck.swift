import UIKit
import Vision

/// Result of the on-device face check on the Confirm Photo screen.
enum FaceCheckResult: Equatable, Sendable {
    case checking
    case oneFace
    case noFace
    case multipleFaces
    /// Vision failed; show no warning.
    case unknown

    init(faceCount: Int) {
        switch faceCount {
        case 0: self = .noFace
        case 1: self = .oneFace
        default: self = .multipleFaces
        }
    }
}

enum FaceCheck {
    /// Counts faces with `VNDetectFaceRectanglesRequest` on a ≤ 768px copy, off the main thread.
    static func run(on image: UIImage) async -> FaceCheckResult {
        let small = PhotoPreparation.redraw(image, maxSide: 768)
        return await Task.detached(priority: .userInitiated) {
            guard let cgImage = small.cgImage else { return FaceCheckResult.unknown }
            let request = VNDetectFaceRectanglesRequest()
            do {
                try VNImageRequestHandler(cgImage: cgImage, orientation: .up).perform([request])
                return FaceCheckResult(faceCount: request.results?.count ?? 0)
            } catch {
                return .unknown
            }
        }.value
    }
}

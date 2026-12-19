import CoreGraphics
import CoreML
import Foundation
import ImageIO
import Vision

/// One detected face. Every point is NORMALISED (0…1) in the upright photo with the origin at the bottom left —
/// Vision's convention and Core Image's — so one set of landmarks serves the preview, the sharp-zoom canvas and the
/// full-resolution save: `pixel(_:in:)` scales it to whatever size is being rendered.
struct FaceLandmarks: Codable, Sendable, Equatable, Hashable {
    var bounds: CGRect
    /// The eye on the LEFT of the photo as seen on screen (smaller x), not Vision's "left" (the person's).
    var leftEye: [CGPoint]
    var rightEye: [CGPoint]
    var leftPupil: CGPoint?
    var rightPupil: CGPoint?
    /// Every landmark (76-point constellation), for the DEBUG overlay.
    var allPoints: [CGPoint]
    /// The lower nose outline (wings, tip) and the nose bridge.
    var nose: [CGPoint] = []
    var noseCrest: [CGPoint] = []
    /// The face's vertical centre line (forehead → chin).
    var medianLine: [CGPoint] = []
    var outerLips: [CGPoint] = []
    var innerLips: [CGPoint] = []
    /// Jaw / cheek outline (ear level round the chin to the other side).
    var faceContour: [CGPoint] = []
    /// Eyebrows, screen sides like the eyes (Retouch keeps them out of the skin mask).
    var leftBrow: [CGPoint] = []
    var rightBrow: [CGPoint] = []

    enum Side: Sendable { case left, right }

    init(bounds: CGRect, leftEye: [CGPoint], rightEye: [CGPoint], leftPupil: CGPoint?, rightPupil: CGPoint?,
         allPoints: [CGPoint], nose: [CGPoint] = [], noseCrest: [CGPoint] = [], medianLine: [CGPoint] = [],
         outerLips: [CGPoint] = [], innerLips: [CGPoint] = [], faceContour: [CGPoint] = [],
         leftBrow: [CGPoint] = [], rightBrow: [CGPoint] = []) {
        self.bounds = bounds
        self.leftEye = leftEye
        self.rightEye = rightEye
        self.leftPupil = leftPupil
        self.rightPupil = rightPupil
        self.allPoints = allPoints
        self.nose = nose
        self.noseCrest = noseCrest
        self.medianLine = medianLine
        self.outerLips = outerLips
        self.innerLips = innerLips
        self.faceContour = faceContour
        self.leftBrow = leftBrow
        self.rightBrow = rightBrow
    }

    private enum CodingKeys: String, CodingKey {
        case bounds, leftEye, rightEye, leftPupil, rightPupil, allPoints, nose, noseCrest, medianLine, outerLips
        case innerLips, faceContour, leftBrow, rightBrow
    }

    /// Older JSON (eyes only) still decodes; missing regions are empty.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func points(_ key: CodingKeys) throws -> [CGPoint] { try c.decodeIfPresent([CGPoint].self, forKey: key) ?? [] }
        self.init(bounds: try c.decode(CGRect.self, forKey: .bounds), leftEye: try points(.leftEye),
                  rightEye: try points(.rightEye), leftPupil: try c.decodeIfPresent(CGPoint.self, forKey: .leftPupil),
                  rightPupil: try c.decodeIfPresent(CGPoint.self, forKey: .rightPupil), allPoints: try points(.allPoints),
                  nose: try points(.nose), noseCrest: try points(.noseCrest), medianLine: try points(.medianLine),
                  outerLips: try points(.outerLips), innerLips: try points(.innerLips), faceContour: try points(.faceContour),
                  leftBrow: try points(.leftBrow), rightBrow: try points(.rightBrow))
    }

    static func centroid(_ points: [CGPoint]) -> CGPoint? {
        guard !points.isEmpty else { return nil }
        return CGPoint(x: points.map(\.x).reduce(0, +) / CGFloat(points.count),
                       y: points.map(\.y).reduce(0, +) / CGFloat(points.count))
    }

    static func pixel(_ point: CGPoint, in size: CGSize) -> CGPoint {
        CGPoint(x: point.x * size.width, y: point.y * size.height)
    }

    /// Top-left-origin view coordinates inside `rect` (the photo as drawn on screen).
    static func viewPoint(_ point: CGPoint, in rect: CGRect) -> CGPoint {
        CGPoint(x: rect.minX + point.x * rect.width, y: rect.minY + (1 - point.y) * rect.height)
    }

    /// The eye's centre (the pupil when Vision found one, else the centre of the eye's points) and its width
    /// (the widest pair of points), in pixels of an image of `size`.
    func eye(_ side: Side, in size: CGSize) -> (center: CGPoint, width: CGFloat)? {
        let points = (side == .left ? leftEye : rightEye).map { Self.pixel($0, in: size) }
        guard points.count >= 2 else { return nil }
        var width: CGFloat = 0
        for i in points.indices {
            for j in points.indices where j > i {
                width = max(width, hypot(points[i].x - points[j].x, points[i].y - points[j].y))
            }
        }
        let centroid = CGPoint(x: points.map(\.x).reduce(0, +) / CGFloat(points.count),
                               y: points.map(\.y).reduce(0, +) / CGFloat(points.count))
        let pupil = (side == .left ? leftPupil : rightPupil).map { Self.pixel($0, in: size) }
        return (pupil ?? centroid, width)
    }

    var area: CGFloat { bounds.width * bounds.height }
}

/// Face landmarks with Vision's `VNDetectFaceLandmarksRequest` (76 points; iOS 17 API — deliberately NOT the newer
/// `DetectFaceLandmarksRequest`, reported to shift landmarks on iOS 26). Runs once per photo on an upright copy of
/// about 1024 px (orientation is already applied by the decode, so Vision sees `.up` and its normalised results are
/// the upright photo's).
enum FaceDetector {
    static let detectionSide: CGFloat = 1024

    struct Result: Sendable {
        let faces: [FaceLandmarks]
        let milliseconds: Double
    }

    /// Decodes `photo` at `detectionSide` (upright) and detects; call off the main thread.
    static func detect(photo: FilterPhoto) -> Result {
        let start = ContinuousClock.now
        guard let image = photo.decode(maxSide: detectionSide) else { return Result(faces: [], milliseconds: 0) }
        let faces = (try? detect(in: image)) ?? []
        return Result(faces: faces, milliseconds: start.duration(to: .now).milliseconds)
    }

    /// Faces in an upright image, largest first.
    static func detect(in image: CGImage) throws -> [FaceLandmarks] {
        let request = VNDetectFaceLandmarksRequest()
        request.constellation = .constellation76Points
        #if targetEnvironment(simulator)
        // The iOS 26 simulator can't always create Vision's GPU inference context ("Could not create inference
        // context"); on the CPU it runs, but its landmark POINTS are unreliable there (they change from run to run;
        // the face box is fine). Simulator checks of the warp use `-landmarks <json>` from tools/beautify_landmarks.swift.
        useCPU(request)
        #endif
        try VNImageRequestHandler(cgImage: image, orientation: .up, options: [:]).perform([request])
        return (request.results ?? []).compactMap(landmarks).sorted { $0.area > $1.area }
    }

    #if targetEnvironment(simulator)
    private static func useCPU(_ request: VNRequest) {
        guard let cpu = MLComputeDevice.allComputeDevices.first(where: { if case .cpu = $0 { true } else { false } }),
              let stages = try? request.supportedComputeStageDevices.keys else { return }
        for stage in stages { request.setComputeDevice(cpu, for: stage) }
    }
    #endif

    private static func landmarks(_ face: VNFaceObservation) -> FaceLandmarks? {
        guard let marks = face.landmarks else { return nil }
        let unit = CGSize(width: 1, height: 1)
        func points(_ region: VNFaceLandmarkRegion2D?) -> [CGPoint] { region?.pointsInImage(imageSize: unit) ?? [] }
        let personLeft = points(marks.leftEye), personRight = points(marks.rightEye)
        guard !personLeft.isEmpty, !personRight.isEmpty else { return nil }
        let pupilA = points(marks.leftPupil).first, pupilB = points(marks.rightPupil).first
        // Screen left = smaller x, whatever Vision calls it.
        let mean = { (p: [CGPoint]) in p.map(\.x).reduce(0, +) / CGFloat(p.count) }
        let swap = mean(personLeft) > mean(personRight)
        let browA = points(marks.leftEyebrow), browB = points(marks.rightEyebrow)
        return FaceLandmarks(bounds: face.boundingBox,
                             leftEye: swap ? personRight : personLeft,
                             rightEye: swap ? personLeft : personRight,
                             leftPupil: swap ? pupilB : pupilA,
                             rightPupil: swap ? pupilA : pupilB,
                             allPoints: points(marks.allPoints),
                             nose: points(marks.nose), noseCrest: points(marks.noseCrest),
                             medianLine: points(marks.medianLine), outerLips: points(marks.outerLips),
                             innerLips: points(marks.innerLips), faceContour: points(marks.faceContour),
                             leftBrow: swap ? browB : browA, rightBrow: swap ? browA : browB)
    }
}

// Beautify test aid (macOS, NOT part of the app): runs the app's face-landmark detection natively on this Mac
// (Vision's VNDetectFaceLandmarksRequest, 76 points, on an upright ~1024px copy) and writes the faces as JSON in the
// app's FaceLandmarks format (normalised, origin bottom left, Left = the eye on the left of the screen, largest face
// first). The iOS 26 simulator's Vision landmarks are unreliable, so simulator screenshots load this JSON with
// `-landmarks <path>` (DEBUG only). Usage:
//   swift tools/beautify_landmarks.swift <image> <out.json>
import Foundation
import ImageIO
import Vision

struct FaceLandmarks: Codable {
    var bounds: CGRect
    var leftEye: [CGPoint]
    var rightEye: [CGPoint]
    var leftPupil: CGPoint?
    var rightPupil: CGPoint?
    var allPoints: [CGPoint]
    var nose: [CGPoint]
    var noseCrest: [CGPoint]
    var medianLine: [CGPoint]
    var outerLips: [CGPoint]
    var innerLips: [CGPoint]
    var faceContour: [CGPoint]
    var leftBrow: [CGPoint]
    var rightBrow: [CGPoint]
}

let args = CommandLine.arguments
guard args.count == 3 else { fatalError("usage: beautify_landmarks.swift <image> <out.json>") }
guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: args[1]) as CFURL, nil),
      let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
          kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
          kCGImageSourceThumbnailMaxPixelSize: 1024,
      ] as CFDictionary) else { fatalError("can't read \(args[1])") }
let request = VNDetectFaceLandmarksRequest()
request.constellation = .constellation76Points
let start = Date()
try VNImageRequestHandler(cgImage: image, orientation: .up).perform([request])
let ms = Date().timeIntervalSince(start) * 1000
let unit = CGSize(width: 1, height: 1)
func points(_ r: VNFaceLandmarkRegion2D?) -> [CGPoint] { r?.pointsInImage(imageSize: unit) ?? [] }
let faces: [FaceLandmarks] = (request.results ?? []).compactMap { face in
    guard let m = face.landmarks else { return nil }
    let a = points(m.leftEye), b = points(m.rightEye)
    guard !a.isEmpty, !b.isEmpty else { return nil }
    let mean = { (p: [CGPoint]) in p.map(\.x).reduce(0, +) / CGFloat(p.count) }
    let swap = mean(a) > mean(b)
    let pa = points(m.leftPupil).first, pb = points(m.rightPupil).first
    return FaceLandmarks(bounds: face.boundingBox, leftEye: swap ? b : a, rightEye: swap ? a : b,
                         leftPupil: swap ? pb : pa, rightPupil: swap ? pa : pb, allPoints: points(m.allPoints),
                         nose: points(m.nose), noseCrest: points(m.noseCrest), medianLine: points(m.medianLine),
                         outerLips: points(m.outerLips), innerLips: points(m.innerLips), faceContour: points(m.faceContour),
                         leftBrow: swap ? points(m.rightEyebrow) : points(m.leftEyebrow),
                         rightBrow: swap ? points(m.leftEyebrow) : points(m.rightEyebrow))
}.sorted { $0.bounds.width * $0.bounds.height > $1.bounds.width * $1.bounds.height }
try JSONEncoder().encode(faces).write(to: URL(fileURLWithPath: args[2]))
print(String(format: "%@: %d face(s), detect %.0f ms (%dx%d)", (args[1] as NSString).lastPathComponent, faces.count, ms,
             image.width, image.height))

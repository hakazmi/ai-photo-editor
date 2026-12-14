// OCR helper for tools/extract_reference.py (tooling only, never part of an app target).
// Usage: swift tools/extract_reference.swift <image> [<image> ...]
// Prints JSON: { "<path>": [ { "text": "...", "confidence": 0.9, "box": [x, y, w, h] } ] }
// Boxes are in pixels with a top-left origin.
import Foundation
import Vision
import ImageIO

func recognize(_ path: String) -> [[String: Any]] {
    let url = URL(fileURLWithPath: path)
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return [] }
    let width = Double(image.width), height = Double(image.height)
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = false
    let handler = VNImageRequestHandler(cgImage: image, options: [:])
    try? handler.perform([request])
    return (request.results ?? []).compactMap { observation in
        guard let candidate = observation.topCandidates(1).first else { return nil }
        let b = observation.boundingBox
        return ["text": candidate.string,
                "confidence": Double(candidate.confidence),
                "box": [b.minX * width, (1 - b.maxY) * height, b.width * width, b.height * height]]
    }
}

var output: [String: Any] = [:]
for path in CommandLine.arguments.dropFirst() { output[path] = recognize(path) }
let data = try JSONSerialization.data(withJSONObject: output, options: [.prettyPrinted, .sortedKeys])
print(String(data: data, encoding: .utf8)!)

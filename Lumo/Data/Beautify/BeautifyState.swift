import CoreGraphics
import Foundation

/// One Beautify slider (shape: −100…+100; Retouch: 0…100; 0 = unchanged). The eyes are two values (as seen on screen).
enum BeautifySlider: String, CaseIterable, Codable, Hashable, Sendable {
    case leftEye, rightEye, noseSize, noseWidth, lipsSize, lipsPlump, faceWidth, vShape, chin, jawline
    case smooth, eyeBags, eyeBright

    /// Retouch sliders go one way (0…100); the shape sliders both ways.
    var isBipolar: Bool { tool != .retouch }
    var range: ClosedRange<Int> { isBipolar ? BeautifyTuning.range : 0...BeautifyTuning.range.upperBound }

    var title: String {
        switch self {
        case .leftEye, .rightEye: "Size"
        case .noseSize, .lipsSize: "Size"
        case .noseWidth, .faceWidth: "Width"
        case .lipsPlump: "Plump"
        case .vShape: "V-shape"
        case .chin: "Chin"
        case .jawline: "Jawline"
        case .smooth: "Smooth"
        case .eyeBags: "Eye Bags"
        case .eyeBright: "Eye Bright"
        }
    }

    var tool: BeautifyTool {
        switch self {
        case .leftEye, .rightEye: .eyes
        case .noseSize, .noseWidth: .nose
        case .lipsSize, .lipsPlump: .lips
        case .faceWidth, .vShape, .chin, .jawline: .face
        case .smooth, .eyeBags, .eyeBright: .retouch
        }
    }
}

/// The Beautify tool row: Presets, Eyes, Nose, Lips, Face, Retouch; each tool but Presets has its sub-tools (one
/// slider each).
enum BeautifyTool: String, CaseIterable, Hashable, Sendable {
    case presets, eyes, nose, lips, face, retouch

    var title: String {
        switch self {
        case .presets: "Presets"
        case .eyes: "Eyes"
        case .nose: "Nose"
        case .lips: "Lips"
        case .face: "Face"
        case .retouch: "Retouch"
        }
    }

    var systemImage: String {
        switch self {
        case .presets: "sparkles"
        case .eyes: "eye"
        case .nose: "nose"
        case .lips: "mouth"
        case .face: "face.smiling"
        case .retouch: "wand.and.stars"
        }
    }

    /// Sub-tools (Eyes has one slider and the Both / Left / Right switch instead).
    var sliders: [BeautifySlider] {
        switch self {
        case .presets: []
        case .eyes: [.leftEye]
        case .nose: [.noseSize, .noseWidth]
        case .lips: [.lipsSize, .lipsPlump]
        case .face: [.faceWidth, .vShape, .chin, .jawline]
        case .retouch: [.smooth, .eyeBags, .eyeBright]
        }
    }
}

enum EyeSide: String, CaseIterable, Hashable, Sendable {
    case both, left, right

    var title: String {
        switch self {
        case .both: "Both"
        case .left: "Left"
        case .right: "Right"
        }
    }
}

/// A preset = a value for every slider (the ones not listed are 0). Values live in `BeautifyTuning.presets`.
enum BeautifyPreset: String, CaseIterable, Codable, Hashable, Sendable {
    case none, natural, glam, cute, slim

    var title: String {
        switch self {
        case .none: "None"
        case .natural: "Natural"
        case .glam: "Glam"
        case .cute: "Cute"
        case .slim: "Slim"
        }
    }

    /// Every slider's value (eyes: both).
    var values: [BeautifySlider: Int] {
        var all: [BeautifySlider: Int] = [:]
        for (slider, value) in BeautifyTuning.presets[self] ?? [:] {
            if slider == .leftEye || slider == .rightEye {
                all[.leftEye] = value
                all[.rightEye] = value
            } else {
                all[slider] = value
            }
        }
        return all
    }
}

/// Beautify settings, part of `EditState` (so undo / redo / compare / Reset work as for Filters and Adjust).
/// Per face (index into the photo's faces, largest first); only faces with a change are stored.
struct BeautifyState: Codable, Hashable, Sendable {
    struct Face: Codable, Hashable, Sendable {
        /// Non-zero sliders only.
        private(set) var values: [BeautifySlider: Int] = [:]

        var isEmpty: Bool { values.isEmpty }

        subscript(slider: BeautifySlider) -> Int {
            get { values[slider] ?? 0 }
            set {
                let v = min(max(newValue, slider.range.lowerBound), slider.range.upperBound)
                values[slider] = v == 0 ? nil : v
            }
        }

        var leftEye: Int { self[.leftEye] }
        var rightEye: Int { self[.rightEye] }

        /// The eye slider's value for `side` (Both: the shared value, or the average when the eyes differ).
        func eyeSize(_ side: EyeSide) -> Int {
            switch side {
            case .left: leftEye
            case .right: rightEye
            case .both: leftEye == rightEye ? leftEye : Int((Double(leftEye + rightEye) / 2).rounded())
            }
        }

        mutating func setEyeSize(_ value: Int, side: EyeSide) {
            if side != .right { self[.leftEye] = value }
            if side != .left { self[.rightEye] = value }
        }

        /// The preset these values are exactly (None when everything is 0); nil = "Custom".
        var preset: BeautifyPreset? {
            BeautifyPreset.allCases.first { $0.values == values }
        }

        mutating func apply(_ preset: BeautifyPreset) {
            values = preset.values.filter { $0.value != 0 }
        }
    }

    private(set) var faces: [Int: Face] = [:]

    subscript(face index: Int) -> Face {
        get { faces[index] ?? Face() }
        set { faces[index] = newValue.isEmpty ? nil : newValue }
    }

    var isEmpty: Bool { faces.isEmpty }
}

extension BeautifyState {
    /// Only the Retouch sliders (the key of the editor's Retouch cache: shape drags don't change it).
    var retouchOnly: BeautifyState {
        var out = BeautifyState()
        for (index, face) in faces {
            for slider in BeautifyTool.retouch.sliders { out[face: index][slider] = face[slider] }
        }
        return out
    }

    /// Only the shape (warp) sliders.
    var shapeOnly: BeautifyState {
        var out = BeautifyState()
        for (index, face) in faces {
            for slider in BeautifySlider.allCases where slider.tool != .retouch { out[face: index][slider] = face[slider] }
        }
        return out
    }
}

extension BeautifyState.Face {
    /// Any Retouch slider is on.
    var hasRetouch: Bool { BeautifyTool.retouch.sliders.contains { self[$0] != 0 } }
    /// Any shape (warp) slider is on.
    var hasShape: Bool { BeautifySlider.allCases.contains { $0.tool != .retouch && self[$0] != 0 } }
}

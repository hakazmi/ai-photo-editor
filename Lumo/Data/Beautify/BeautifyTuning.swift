import CoreGraphics
import Foundation

/// Every tunable Beautify constant, in one place.
enum BeautifyTuning {
    static let range = -100...100
    static let eyeRange = range

    // Eyes
    /// Effect radius round each eye = this × the eye's width.
    static let eyeRadiusToWidth: CGFloat = 1.4
    /// At ±100 the eye's width grows / shrinks by this fraction.
    static let maxEyeSizeChange: CGFloat = 0.15

    // Nose
    static let noseRadiusToWidth: CGFloat = 1.5
    static let maxNoseSizeChange: CGFloat = 0.12
    static let maxNoseWidthChange: CGFloat = 0.15

    // Lips
    static let lipsRadiusToWidth: CGFloat = 1.3
    static let maxLipsSizeChange: CGFloat = 0.12
    static let maxLipsPlumpChange: CGFloat = 0.15

    // Face shape (pushes on the jaw / cheek contour, in fractions of the face width W or height H)
    /// Radius of each contour push = this × W (tight round the contour, so the background barely moves).
    static let contourRadiusToFaceWidth: CGFloat = 0.18
    /// Contour anchors are spaced this × the push radius apart along the contour.
    static let contourAnchorSpacing: CGFloat = 0.5
    static let maxFaceWidthPush: CGFloat = 0.06   // × W
    static let maxVShapePush: CGFloat = 0.07      // × W
    static let maxJawlinePush: CGFloat = 0.06     // × W
    static let maxChinPush: CGFloat = 0.05        // × H
    static let chinRadiusToFaceWidth: CGFloat = 0.3
    /// No anchor ever moves more than this × its push radius (all face tools together): no folding, stays subtle.
    static let maxPushToRadius: CGFloat = 0.35

    // Retouch (Smooth = frequency separation on a skin mask; Eye Bags; Eye Bright). Radii are fractions of the face
    // width W (or the eye's width / height), so preview, sharp zoom and save match at their own sizes.
    /// Fine texture (pores) = the image minus a Gaussian blur of this × W (σ, at least `minFineSigma` px).
    static let smoothFineSigmaToFaceWidth: CGFloat = 0.004
    static let minFineSigma: CGFloat = 0.6
    /// Guided-filter box radius (the blotches / blemishes it flattens) = this × W.
    static let smoothRadiusToFaceWidth: CGFloat = 0.04
    /// Guided-filter ε (linear RGB variance): local variance well above this counts as an edge and stays.
    static let smoothEpsilon: CGFloat = 0.003
    /// At Smooth 100 this share of the fine texture stays (flat skin); edges keep all of it. Never plastic.
    static let smoothTextureKeep: CGFloat = 0.4
    /// Skin-colour gate (cheek samples): distance in standard deviations of chromaticity (r, g) and log luminance;
    /// fully skin up to `skinGateInner`, none from `skinGateOuter`. σ floors stop a very even cheek from gating
    /// everything out.
    static let skinGateInner: Float = 2.0
    static let skinGateOuter: Float = 3.5
    static let skinChromaSigmaFloor: Float = 0.012
    static let skinLumaSigmaFloor: Float = 0.30
    /// The forehead is estimated above the eye line: this × (eye line → chin).
    static let foreheadToEyeChin: CGFloat = 0.75
    /// Skin-mask feathering (× W): the outer edge, and the eyes / brows / lips / nostrils kept out.
    static let skinOuterFeather: CGFloat = 0.035
    static let skinExclusionFeather: CGFloat = 0.012
    /// Eyes and lips are kept out with this margin (× eye height / lip height); brows and nostrils as strokes.
    static let eyeExclusionMargin: CGFloat = 0.45
    static let browStrokeToEyeWidth: CGFloat = 0.28
    static let nostrilStrokeToNoseWidth: CGFloat = 0.16
    /// Cached mask resolution (long side of the face region, px); the skin colour is sampled on a decode this big.
    static let maskSide: CGFloat = 512
    static let skinSampleSide: CGFloat = 1024

    /// Eye-bag crescent below the lower lid: gap and depth × the eye height (eye height at least
    /// `minEyeHeightToWidth` × eye width), feathered by `eyeBagFeather` × eye height.
    static let eyeBagGap: CGFloat = 0.1
    static let eyeBagDepth: CGFloat = 0.5
    static let eyeBagFeather: CGFloat = 0.3
    static let minEyeHeightToWidth: CGFloat = 0.3
    /// At 100 the crescent's low-frequency brightness / colour moves this far toward the cheek below it (lift only).
    static let maxEyeBagLift: CGFloat = 0.55
    /// Low-frequency blur for Eye Bags = this × eye width; the cheek reference sits this × eye height lower.
    static let eyeBagBlurToEyeWidth: CGFloat = 0.18
    static let eyeBagReferenceOffset: CGFloat = 1.1

    /// Eye Bright: skipped when eye height / width is below this (closed eye).
    static let closedEyeRatio: CGFloat = 0.12
    static let eyeBrightFeatherToEyeWidth: CGFloat = 0.05
    /// At 100: brightness gain (scaled by (1 − luminance), so whites never glow), local contrast (blur 0.12 × eye width)
    /// and sharpening (blur 0.015 × eye width).
    static let maxEyeBrightness: Float = 0.2
    static let maxEyeLocalContrast: Float = 0.12
    static let maxEyeSharpen: Float = 0.35
    static let eyeContrastBlurToEyeWidth: CGFloat = 0.12
    static let eyeSharpenBlurToEyeWidth: CGFloat = 0.015

    /// Preset values (sliders not listed are 0; eyes = both eyes).
    static let presets: [BeautifyPreset: [BeautifySlider: Int]] = [
        .none: [:],
        .natural: [.leftEye: 15, .faceWidth: 15, .noseWidth: 10, .smooth: 20, .eyeBags: 20],
        .glam: [.leftEye: 25, .vShape: 25, .noseSize: 15, .lipsPlump: 20, .smooth: 35, .eyeBags: 30, .eyeBright: 25],
        .cute: [.leftEye: 35, .chin: -20, .faceWidth: 20, .noseSize: 15, .smooth: 30, .eyeBags: 25, .eyeBright: 20],
        .slim: [.faceWidth: 40, .vShape: 30, .jawline: 25, .smooth: 15],
    ]

    /// Strength `s` of a (directional) scale so that a point at `edge` × radius from the centre ends up at k times
    /// its distance, k = 1 + maxChange × value / 100. Exact for the kernel's falloff; never folds for |s| < 1.
    static func scaleStrength(_ value: Int, maxChange: CGFloat, edge: CGFloat) -> CGFloat {
        let v = CGFloat(min(max(value, range.lowerBound), range.upperBound))
        guard v != 0 else { return 0 }
        let k = 1 + maxChange * v / 100
        return (1 - 1 / k) / LocalWarp.falloff(min(k * edge, 0.999))
    }

    static func eyeStrength(_ value: Int) -> CGFloat {
        scaleStrength(value, maxChange: maxEyeSizeChange, edge: 0.5 / eyeRadiusToWidth)
    }
}

import CoreImage
import CoreImage.CIFilterBuiltins

/// The Adjust tools as one Core Image chain, applied after the filter:
///
///     Exposure → Brightness → Contrast → Highlights/Shadows → Brilliance → Black Point → Saturation → Vibrance
///     → Warmth/Tint (one CITemperatureAndTint) → Sharpen → Bloom → Vignette → Grain
///
/// Tools at 0 add no stage (all at 0 returns the input unchanged). Every pixel size (sharpen, bloom, grain,
/// vignette, brilliance, highlight/shadow radius) scales with the image's long side, so the ~1600px preview and
/// the full-resolution export look the same. Tone curves run on sRGB-encoded values (perceptual), the rest in
/// Core Image's linear working space.
enum AdjustPipeline {
    /// Rendering order (stage names; Warmth and Tint share "temperatureAndTint", Highlights/Shadows share one).
    static let renderOrder = ["exposure", "brightness", "contrast", "highlightsShadows", "brilliance", "blackPoint",
                              "saturation", "vibrance", "temperatureAndTint", "sharpen", "bloom", "vignette", "grain"]

    /// Long side the pixel sizes are designed at.
    static let referenceSide: CGFloat = 1600

    struct Stage {
        let name: String
        let apply: (CIImage) -> CIImage
    }

    static func apply(_ state: EditState, to input: CIImage) -> CIImage {
        stages(for: state, extent: input.extent).reduce(input) { image, stage in
            stage.apply(image).cropped(to: input.extent)
        }
    }

    /// The non-zero stages for `state`, in rendering order.
    static func stages(for state: EditState, extent: CGRect) -> [Stage] {
        let scale = max(extent.width, extent.height) / referenceSide
        let v = { (tool: AdjustTool) in Double(state[tool]) / 100 }
        var stages: [Stage] = []
        func add(_ name: String, _ apply: @escaping (CIImage) -> CIImage) { stages.append(Stage(name: name, apply: apply)) }

        if state[.exposure] != 0 {
            let ev = Float(1.5 * v(.exposure))
            add("exposure") { $0.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: ev]) }
        }
        if state[.brightness] != 0 {
            // Midtone gamma (blacks and whites stay put): +100 → γ 0.6, −100 → γ 1.65.
            let gamma = pow(2, -0.72 * v(.brightness))
            add("brightness") { encoded($0) { toneCurve($0) { pow($0, gamma) } } }
        }
        if state[.contrast] != 0 {
            let k = 0.1 * v(.contrast)   // S-curve around mid-grey; ends anchored, nothing clips
            add("contrast") { encoded($0) { curve($0, [0, 0.25 - k, 0.5, 0.75 + k, 1]) } }
        }
        if state[.highlights] != 0 || state[.shadows] != 0 {
            let h = v(.highlights), s = v(.shadows)
            add("highlightsShadows") { image in
                var out = image
                if h < 0 || s != 0 {
                    out = out.applyingFilter("CIHighlightShadowAdjust", parameters: [
                        "inputRadius": 12 * scale, "inputShadowAmount": 0.8 * s, "inputHighlightAmount": 1 + 0.85 * min(h, 0),
                    ])
                }
                if h > 0 { out = encoded(out) { curve($0, [0, 0.25, 0.5, 0.75 + 0.07 * h, 1]) } }
                return out
            }
        }
        if state[.brilliance] != 0 {
            let b = v(.brilliance)
            add("brilliance") { image in
                // Lift shadows + pull highlights (reverse when negative), plus large-radius local contrast.
                var out = image.applyingFilter("CIHighlightShadowAdjust", parameters: [
                    "inputRadius": 12 * scale, "inputShadowAmount": 0.7 * b, "inputHighlightAmount": 1 - 0.4 * max(b, 0),
                ])
                if b < 0 { out = encoded(out) { curve($0, [0, 0.25, 0.5, 0.75 - 0.05 * b, 1]) } }
                return out.clampedToExtent().applyingFilter("CIUnsharpMask", parameters: [
                    kCIInputRadiusKey: 24 * scale, kCIInputIntensityKey: 0.15 * b,
                ])
            }
        }
        if state[.blackPoint] != 0 {
            let p = v(.blackPoint)
            add("blackPoint") { image in
                encoded(image) { encodedImage in
                    // + crushes: (x − b)/(1 − b), clipped at 0. − fades: f + x(1 − f).
                    let b = CGFloat(0.16 * max(p, 0)), f = CGFloat(0.16 * max(-p, 0))
                    let gain = p > 0 ? 1 / (1 - b) : 1 - f, bias = p > 0 ? -b / (1 - b) : f
                    return encodedImage.applyingFilter("CIColorMatrix", parameters: [
                        "inputRVector": CIVector(x: gain, y: 0, z: 0, w: 0),
                        "inputGVector": CIVector(x: 0, y: gain, z: 0, w: 0),
                        "inputBVector": CIVector(x: 0, y: 0, z: gain, w: 0),
                        "inputBiasVector": CIVector(x: bias, y: bias, z: bias, w: 0),
                    ]).applyingFilter("CIColorClamp", parameters: [
                        "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0),
                        "inputMaxComponents": CIVector(x: 1e4, y: 1e4, z: 1e4, w: 1),
                    ])
                }
            }
        }
        if state[.saturation] != 0 {
            let s = v(.saturation)
            let amount = s < 0 ? 1 + s : 1 + 0.9 * s
            add("saturation") { $0.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: amount]) }
        }
        if state[.vibrance] != 0 {
            let amount = Float(v(.vibrance))
            add("vibrance") { $0.applyingFilter("CIVibrance", parameters: ["inputAmount": amount]) }
        }
        if state[.warmth] != 0 || state[.tint] != 0 {
            let neutral = temperatureNeutral(warmth: v(.warmth), tint: v(.tint))
            add("temperatureAndTint") {
                $0.applyingFilter("CITemperatureAndTint", parameters: [
                    "inputNeutral": neutral, "inputTargetNeutral": CIVector(x: 6500, y: 0),
                ])
            }
        }
        if state[.sharpen] != 0 {
            let amount = 0.7 * v(.sharpen)
            add("sharpen") {
                $0.clampedToExtent().applyingFilter("CISharpenLuminance", parameters: [
                    kCIInputSharpnessKey: amount, kCIInputRadiusKey: 1.6 * scale,
                ])
            }
        }
        if state[.bloom] != 0 {
            let amount = 0.7 * v(.bloom)
            add("bloom") {
                $0.clampedToExtent().applyingFilter("CIBloom", parameters: [
                    kCIInputRadiusKey: 0.02 * referenceSide * scale, kCIInputIntensityKey: amount,
                ])
            }
        }
        if state[.vignette] != 0 {
            let amount = v(.vignette)
            add("vignette") { image in
                let e = image.extent
                return image.applyingFilter("CIVignetteEffect", parameters: [
                    kCIInputCenterKey: CIVector(x: e.midX, y: e.midY),
                    kCIInputRadiusKey: 0.8 * hypot(e.width, e.height) / 2,
                    kCIInputIntensityKey: amount, "inputFalloff": 0.55,
                ])
            }
        }
        if state[.grain] != 0 {
            let amount = 0.8 * v(.grain)
            add("grain") { FilterPipeline.addGrain(to: $0, amount: amount, size: 1) }
        }
        return stages
    }

    /// CITemperatureAndTint source neutral (target is 6500K/0): + warmth → warmer (orange), + tint → magenta.
    /// Warmth moves ±45 mired, which looks equally strong both ways (+100 ≈ 9200K, −100 ≈ 5000K source neutral).
    static func temperatureNeutral(warmth: Double, tint: Double) -> CIVector {
        let mired = 1_000_000 / 6500 - 45 * warmth
        return CIVector(x: 1_000_000 / mired, y: 50 * tint)
    }

    // MARK: Helpers

    /// Runs `body` on sRGB-encoded values (tone curves are perceptual there), then back to linear.
    static func encoded(_ image: CIImage, _ body: (CIImage) -> CIImage) -> CIImage {
        body(image.applyingFilter("CILinearToSRGBToneCurve")).applyingFilter("CISRGBToneCurveToLinear")
    }

    /// CIToneCurve through y at x = 0, 0.25, 0.5, 0.75, 1.
    static func curve(_ image: CIImage, _ y: [Double]) -> CIImage {
        var params: [String: Any] = [:]
        for (i, value) in y.enumerated() {
            params["inputPoint\(i)"] = CIVector(x: CGFloat(i) * 0.25, y: CGFloat(value))
        }
        return image.applyingFilter("CIToneCurve", parameters: params)
    }

    static func toneCurve(_ image: CIImage, _ f: (Double) -> Double) -> CIImage {
        curve(image, (0...4).map { f(Double($0) * 0.25) })
    }
}

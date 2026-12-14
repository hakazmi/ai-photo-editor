import CoreImage
import CoreImage.CIFilterBuiltins

/// Pure description of an edit as a Core Image graph (nothing is rendered here):
///
///     input → LUT → mix with input by intensity → bloom → vignette → grain
///
/// Effects are sized relative to the image (long side / half-diagonal), so a 1600px preview and a
/// 12MP export look the same, and scaled by intensity, so intensity 0 returns the input unchanged.
enum FilterPipeline {
    /// Grain cell size in pixels at this long side, for `size` 1 (≈1.2px at 1600px).
    static func grainCellSize(longSide: CGFloat, size: Double) -> CGFloat {
        max(1, longSide / 1600 * 1.2 * CGFloat(size))
    }

    /// `input` must already be upright (orientation applied).
    static func apply(_ state: EditState, to input: CIImage, filter: FilterDefinition?, cube: LUTCube?) -> CIImage {
        let strength = min(max(state.intensity, 0), 1)
        guard let filter, strength > 0 else { return input }
        let extent = input.extent
        let longSide = max(extent.width, extent.height)
        var image = input

        if let cube {
            let lut = CIFilter.colorCubeWithColorSpace()
            lut.inputImage = input
            lut.cubeDimension = Float(cube.dimension)
            lut.cubeData = cube.data
            lut.colorSpace = CGColorSpace(name: CGColorSpace.sRGB)
            if let graded = lut.outputImage {
                image = strength >= 1 ? graded : mix(input, graded, amount: strength)
            }
        }

        let effects = filter.effects
        if effects.bloom.intensity > 0 {
            let bloom = CIFilter.bloom()
            bloom.inputImage = image.clampedToExtent()
            bloom.radius = Float(effects.bloom.radius * longSide)
            bloom.intensity = Float(effects.bloom.intensity * strength)
            image = bloom.outputImage?.cropped(to: extent) ?? image
        }

        if effects.vignette.intensity > 0 {
            let vignette = CIFilter.vignetteEffect()
            vignette.inputImage = image
            vignette.center = CGPoint(x: extent.midX, y: extent.midY)
            vignette.radius = Float(effects.vignette.radius * hypot(extent.width, extent.height) / 2)
            vignette.intensity = Float(effects.vignette.intensity * strength)
            vignette.falloff = 0.6
            image = vignette.outputImage?.cropped(to: extent) ?? image
        }

        if effects.grain.amount > 0 {
            image = addGrain(to: image, amount: effects.grain.amount * strength, size: effects.grain.size)
        }
        return image
    }

    /// `a` → `b` by `amount` (0 = a, 1 = b), mixed on sRGB-encoded values (not linear light), i.e.
    /// `a + (b − a) × amount` per channel — the same blend the filters were fitted to in `tools/fit_filters.py`.
    static func mix(_ a: CIImage, _ b: CIImage, amount: Double) -> CIImage {
        let dissolve = CIFilter.dissolveTransition()
        dissolve.inputImage = a.applyingFilter("CILinearToSRGBToneCurve")
        dissolve.targetImage = b.applyingFilter("CILinearToSRGBToneCurve")
        dissolve.time = Float(amount)
        return dissolve.outputImage?.applyingFilter("CISRGBToneCurveToLinear") ?? b
    }

    /// Monochrome noise around mid-grey, cells scaled to the image size, soft-light blended.
    static func grainLayer(extent: CGRect, amount: Double, size: Double) -> CIImage {
        let cell = grainCellSize(longSide: max(extent.width, extent.height), size: size)
        // CIRandomGenerator isn't bounded to 0…1 (a few cells reach ~4), which soft-light turns into white
        // speckles: clamp the noise first.
        let noise = (CIFilter.randomGenerator().outputImage ?? CIImage(color: .gray))
            .applyingFilter("CIColorClamp", parameters: [
                "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1),
            ])
        let gain = CGFloat(min(max(amount, 0), 1)) * 0.55
        let gray = CIFilter.colorMatrix()
        gray.inputImage = noise
        gray.rVector = CIVector(x: gain, y: 0, z: 0, w: 0)
        gray.gVector = CIVector(x: gain, y: 0, z: 0, w: 0)
        gray.bVector = CIVector(x: gain, y: 0, z: 0, w: 0)
        gray.aVector = CIVector(x: 0, y: 0, z: 0, w: 0)
        gray.biasVector = CIVector(x: 0.5 - gain / 2, y: 0.5 - gain / 2, z: 0.5 - gain / 2, w: 1)
        return (gray.outputImage ?? noise)
            .transformed(by: CGAffineTransform(scaleX: cell, y: cell))
            .cropped(to: extent)
    }

    /// Soft-light grain over `image` (also the Adjust tool's Grain).
    static func addGrain(to image: CIImage, amount: Double, size: Double) -> CIImage {
        let blend = CIFilter.softLightBlendMode()
        blend.inputImage = grainLayer(extent: image.extent, amount: amount, size: size)
        blend.backgroundImage = image
        return blend.outputImage?.cropped(to: image.extent) ?? image
    }
}

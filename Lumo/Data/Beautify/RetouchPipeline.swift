import CoreImage
import Foundation

/// Retouch (Smooth, Eye Bags, Eye Bright) as a Core Image graph, per face, on the ORIGINAL pixels with the original
/// landmarks (before the warps). Every radius is a fraction of the face width at the size being rendered, and the
/// cached mask is normalised, so preview, sharp zoom and save match. All sliders at 0: the input itself.
enum RetouchPipeline {
    static func apply(_ state: BeautifyState, faces: [FaceLandmarks], retouch: [RetouchFace?], to input: CIImage) -> CIImage {
        var output = input
        for (index, settings) in state.faces.sorted(by: { $0.key < $1.key }) where settings.hasRetouch {
            guard faces.indices.contains(index), retouch.indices.contains(index), let model = retouch[index] else { continue }
            output = apply(settings, face: faces[index], model: model, to: output)
        }
        return output
    }

    static func apply(_ s: BeautifyState.Face, face: FaceLandmarks, model: RetouchFace, to input: CIImage) -> CIImage {
        let extent = input.extent
        guard let kernel = RetouchKernels.retouch, let frame = FaceFrame(face, size: extent.size) else { return input }
        let W = frame.width
        let region = CGRect(x: extent.minX + model.region.minX * extent.width, y: extent.minY + model.region.minY * extent.height,
                            width: model.region.width * extent.width, height: model.region.height * extent.height)
        let smooth = Float(s[.smooth]) / 100, bags = Float(s[.eyeBags]) / 100, bright = Float(s[.eyeBright]) / 100
        let eyeW = max(model.eyeWidth(W), 1), eyeH = max(model.eyeHeight(W), 1)
        let margin = max(W * BeautifyTuning.smoothRadiusToFaceWidth * 3, eyeH * BeautifyTuning.eyeBagReferenceOffset * 2) + 8
        let work = region.insetBy(dx: -margin, dy: -margin).intersection(extent)
        let I = input.clampedToExtent().cropped(to: work)
        let src = input.clampedToExtent()

        // Mask (normalised, cached) → this size.
        let maskImage = CIImage(cgImage: model.mask, options: [.colorSpace: NSNull()])
            .transformed(by: CGAffineTransform(translationX: region.minX, y: region.minY)
                .scaledBy(x: region.width / CGFloat(model.mask.width), y: region.height / CGFloat(model.mask.height)))

        var G = I, meanA = I, meanB = I
        if smooth > 0, let guidedA = RetouchKernels.guidedA, let guidedB = RetouchKernels.guidedB {
            let sigma = max(W * BeautifyTuning.smoothFineSigmaToFaceWidth, BeautifyTuning.minFineSigma)
            G = src.applyingGaussianBlur(sigma: sigma).cropped(to: work)
            let r = max(W * BeautifyTuning.smoothRadiusToFaceWidth, 1)
            let box = { (image: CIImage) in image.clampedToExtent().applyingFilter("CIBoxBlur", parameters: [kCIInputRadiusKey: r]).cropped(to: work) }
            let meanG = box(G)
            let meanGG = box(G.applyingFilter("CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: G]))
            let eps = BeautifyTuning.smoothEpsilon
            // (inputs cropped to `work` = the kernels' extent; see the note on the final kernel)
            if let a = guidedA.apply(extent: work, arguments: [meanG, meanGG, eps]),
               let b = guidedB.apply(extent: work, arguments: [meanG, a]) {
                meanA = box(a)
                meanB = box(b)
            }
        }
        var bagLow = I, bagRef = I
        if bags > 0 {
            bagLow = src.applyingGaussianBlur(sigma: eyeW * BeautifyTuning.eyeBagBlurToEyeWidth).cropped(to: work)
            // bagRef(p) = bagLow(p − v·offset): the cheek below each crescent pixel.
            let shift = frame.vector(0, eyeH * BeautifyTuning.eyeBagReferenceOffset)
            bagRef = src.applyingGaussianBlur(sigma: eyeW * BeautifyTuning.eyeBagBlurToEyeWidth)
                .transformed(by: CGAffineTransform(translationX: shift.dx, y: shift.dy)).cropped(to: work)
        }
        var eyeLow = I, eyeFine = I
        if bright > 0 {
            eyeLow = src.applyingGaussianBlur(sigma: eyeW * BeautifyTuning.eyeContrastBlurToEyeWidth).cropped(to: work)
            eyeFine = src.applyingGaussianBlur(sigma: max(eyeW * BeautifyTuning.eyeSharpenBlurToEyeWidth, 0.5)).cropped(to: work)
        }
        let skin = model.skin
        // Every input cropped to the kernel's extent: a colour kernel whose inputs reach beyond its extent is not
        // clipped by Core Image (fused with the composite, it ran over the whole photo).
        let images = [I, G, meanA, meanB, maskImage, bagLow, bagRef, eyeLow, eyeFine].map { $0.cropped(to: region) }
        let arguments: [Any] = images + [
            CIVector(x: CGFloat(smooth), y: CGFloat(bags), z: CGFloat(bright), w: BeautifyTuning.smoothTextureKeep),
            CIVector(x: CGFloat(skin.meanR), y: CGFloat(skin.meanG), z: CGFloat(1 / skin.sigmaR), w: CGFloat(1 / skin.sigmaG)),
            CIVector(x: CGFloat(skin.meanLogY), y: CGFloat(1 / skin.sigmaLogY), z: CGFloat(BeautifyTuning.skinGateInner),
                     w: CGFloat(BeautifyTuning.skinGateOuter)),
            CIVector(x: CGFloat(BeautifyTuning.maxEyeBrightness), y: CGFloat(BeautifyTuning.maxEyeLocalContrast),
                     z: CGFloat(BeautifyTuning.maxEyeSharpen), w: BeautifyTuning.maxEyeBagLift),
        ] as [Any]
        guard let patch = kernel.apply(extent: region, arguments: arguments) else { return input }
        return patch.composited(over: input).cropped(to: extent)
    }
}

extension RetouchFace {
    /// Eye width / height in pixels at the size where the face is `faceWidth` wide (stored as fractions of W).
    func eyeWidth(_ faceWidth: CGFloat) -> CGFloat { eyeWidthToFace * faceWidth }
    func eyeHeight(_ faceWidth: CGFloat) -> CGFloat { eyeHeightToFace * faceWidth }
}

import Foundation

/// Beautify editing. Same rules as Adjust: a slider renders live, release = one undo step, double-tap = back to 0
/// (one step), Reset = all Beautify back to 0 for every face (one step), a preset = one step.
extension EditSession {
    /// Faces were looked for and at least one was found.
    var hasFaces: Bool { !faces.isEmpty }

    /// The selected face's landmarks failed the self-check.
    var selectedFaceLooksWrong: Bool { faceChecks[selectedFace] != nil }

    /// Beautify can edit the selected face. DEBUG keeps the tools on for a face that failed the check (a badge shows
    /// instead); Release turns them off ("Couldn't map this face").
    var canBeautifySelectedFace: Bool {
        #if DEBUG
        hasFaces
        #else
        hasFaces && !selectedFaceLooksWrong
        #endif
    }

    var selectedBeautify: BeautifyState.Face { state.beautify[face: selectedFace] }

    /// The slider shown for the open tool (nil for Presets).
    var currentSlider: BeautifySlider? {
        switch beautifyTool {
        case .presets: nil
        case .eyes: .leftEye
        default: beautifySubTool[beautifyTool] ?? beautifyTool.sliders.first
        }
    }

    /// The open slider's value (eyes: for the chosen side).
    var currentSliderValue: Int {
        guard let slider = currentSlider else { return 0 }
        return slider.tool == .eyes ? selectedBeautify.eyeSize(eyeSide) : selectedBeautify[slider]
    }

    /// Live slider change (renders, no undo step).
    func setCurrentSlider(_ value: Int) {
        guard let slider = currentSlider else { return }
        if slider.tool == .eyes { setEyeSize(value) } else { setBeautify(slider, value) }
    }

    func resetCurrentSlider() {
        commit()
        setCurrentSlider(0)
        commit()
    }

    func setBeautify(_ slider: BeautifySlider, _ value: Int) {
        guard canBeautifySelectedFace else { return }
        let face = selectedFace
        updateBeautify { $0[face: face][slider] = value }
    }

    var eyeSize: Int { selectedBeautify.eyeSize(eyeSide) }

    func setEyeSize(_ value: Int) {
        guard canBeautifySelectedFace else { return }
        let face = selectedFace, side = eyeSide
        updateBeautify { $0[face: face].setEyeSize(value, side: side) }
    }

    func resetEyeSize() {
        commit()
        setEyeSize(0)
        commit()
    }

    /// The selected face's preset (None when untouched); nil = Custom.
    var selectedPreset: BeautifyPreset? { selectedBeautify.preset }

    /// Sets every slider of the selected face to `preset` (None = all 0) as one undo step.
    func applyPreset(_ preset: BeautifyPreset) {
        guard canBeautifySelectedFace else { return }
        commit()
        let face = selectedFace
        updateBeautify { $0[face: face].apply(preset) }
        commit()
    }

    func resetBeautify() {
        commit()
        guard state.hasBeautify else { return }
        updateBeautify { $0 = BeautifyState() }
        commit()
    }

    /// Sets values as one undo step (DEBUG `-eyes`, `-beautify`).
    func applyBeautify(_ values: [BeautifySlider: Int]) {
        commit()
        let face = selectedFace
        updateBeautify { state in values.forEach { state[face: face][$0.key] = $0.value } }
        commit()
    }

    func applyEyeSize(_ value: Int) {
        commit()
        setEyeSize(value)
        commit()
    }
}

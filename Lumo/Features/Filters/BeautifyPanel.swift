import SwiftUI

/// Beautify (free, on device): Presets, Eyes, Nose, Lips, Face, Retouch (0…100 sliders). Same 168pt budget as Filters and Adjust (header 32 with
/// the sub-tool picker, slider / preset row 52, tools 84), so the photo never jumps. No face: "No face found in this
/// photo" and the controls are off. Several faces: markers on the photo pick the face (`EditorPhotoArea`); each face
/// keeps its own values and preset.
struct BeautifyPanel: View {
    let session: EditSession

    private var enabled: Bool { session.canBeautifySelectedFace }

    var body: some View {
        VStack(spacing: 0) {
            header
            middleRow
                .frame(height: EditorFilterPanel.sliderRow)
                .padding(.vertical, EditorFilterPanel.sliderPadding)
            toolRow
                .frame(height: FilterStrip.thumbSize.height)
        }
        .frame(height: EditorFilterPanel.height, alignment: .top)
        .animation(.easeOut(duration: 0.2), value: session.state.hasBeautify)
    }

    // MARK: Header: the open tool's sub-tools

    private var header: some View {
        HStack(spacing: 8) {
            subTools
                .disabled(!enabled)
                .opacity(enabled ? 1 : 0.4)
            Spacer(minLength: 0)
            #if DEBUG
            Button {
                session.showsLandmarks.toggle()
            } label: {
                Image(systemName: session.showsLandmarks ? "face.dashed.fill" : "face.dashed")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(session.showsLandmarks ? LumoColor.textPrimary : LumoColor.textTertiary)
                    .frame(width: 28, height: CategoryBar.height)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Show landmarks (debug)")
            .accessibilityIdentifier("beautify.landmarks")
            #endif
            if session.state.hasBeautify {
                Button("Reset") { session.resetBeautify() }
                    .buttonStyle(.plain)
                    .lumoStyle(.captionStrong)
                    .foregroundStyle(LumoColor.textPrimary)
                    .frame(minHeight: CategoryBar.height)
                    .contentShape(Rectangle())
                    .accessibilityLabel("Reset Beautify")
                    .accessibilityIdentifier("beautify.reset")
                    .transition(.opacity)
            }
        }
        .frame(height: CategoryBar.height)
        .padding(.leading, LumoSpacing.textMargin - 4)
        .padding(.trailing, LumoSpacing.textMargin - 6)
    }

    @ViewBuilder
    private var subTools: some View {
        switch session.beautifyTool {
        case .presets:
            HStack(spacing: 6) {
                Text(session.faces.count > 1 ? "Presets · Face \(session.selectedFace + 1)" : "Presets")
                    .lumoStyle(.captionStrong)
                    .foregroundStyle(LumoColor.textSecondary)
                if session.selectedPreset == nil {
                    CardTag(text: "Custom")
                        .accessibilityIdentifier("beautify.preset.custom")
                }
            }
            .accessibilityIdentifier("beautify.title")
        case .eyes:
            SubToolPicker(options: EyeSide.allCases.map { ($0, $0.title) },
                          selection: Binding(get: { session.eyeSide }, set: { session.eyeSide = $0 }))
                .accessibilityIdentifier("beautify.side")
        case let tool:
            SubToolPicker(options: tool.sliders.map { ($0, $0 == .faceWidth ? "Slim" : $0.title) },
                          selection: Binding(get: { session.currentSlider ?? tool.sliders[0] },
                                             set: { session.beautifySubTool[tool] = $0 }))
                .accessibilityIdentifier("beautify.subTools")
        }
    }

    // MARK: Middle: slider, presets or a message

    @ViewBuilder
    private var middleRow: some View {
        switch session.faceDetection {
        case .pending:
            HStack(spacing: 8) {
                ProgressView().tint(LumoColor.textSecondary)
                Text("Finding faces…").lumoStyle(.callout).foregroundStyle(LumoColor.textSecondary)
            }
            .frame(maxWidth: .infinity)
        case .done(count: 0):
            message("No face found in this photo", id: "beautify.noFace")
        case .done where !enabled:
            message("Couldn't map this face. Try another photo.", id: "beautify.unmapped")
        case .done:
            if session.beautifyTool == .presets { presets } else { slider }
        }
    }

    private func message(_ text: String, id: String) -> some View {
        Text(text)
            .lumoStyle(.callout)
            .foregroundStyle(LumoColor.textSecondary)
            .frame(maxWidth: .infinity)
            .accessibilityIdentifier(id)
    }

    private var slider: some View {
        let slider = session.currentSlider ?? .leftEye
        let title = switch slider.tool {
        case .eyes: "Eye size"
        case .retouch: slider.title
        default: "\(slider.tool.title) \(slider == .faceWidth ? "slim" : slider.title.lowercased())"
        }
        return HStack(spacing: 12) {
            AdjustSlider(title: title, range: slider.range, isBipolar: slider.isBipolar, value: session.currentSliderValue,
                         onChange: { session.setCurrentSlider($0) }, onRelease: { session.commit() },
                         onReset: { session.resetCurrentSlider() }, identifier: "beautify.slider")
                .id("\(session.selectedFace)-\(slider.rawValue)-\(session.eyeSide.rawValue)")   // fresh drag state
            Text(slider.isBipolar ? AdjustTool.label(session.currentSliderValue) : "\(session.currentSliderValue)")
                .lumoStyle(.callout)
                .monospacedDigit()
                .foregroundStyle(LumoColor.textPrimary)
                .frame(width: 40, alignment: .trailing)
                .accessibilityIdentifier("beautify.sliderValue")
        }
        .padding(.horizontal, LumoSpacing.textMargin)
    }

    private var presets: some View {
        HStack(spacing: 6) {
            ForEach(BeautifyPreset.allCases, id: \.self) { preset in
                let selected = session.selectedPreset == preset
                Button { session.applyPreset(preset) } label: {
                    Text(preset.title)
                        .lumoStyle(.captionStrong)
                        .foregroundStyle(selected ? LumoColor.inkOnIridescent : LumoColor.textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .background {
                            if selected { IridescentPill() } else { Capsule().fill(.clear).glassBackground(in: Capsule()) }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
                .accessibilityIdentifier("beautify.preset.\(preset.rawValue)")
            }
        }
        .padding(.horizontal, LumoSpacing.cardMargin)
        .sensoryFeedback(.selection, trigger: session.selectedPreset)
    }

    // MARK: Tools

    /// Six tools: spread evenly when they fit (iPhone 17), otherwise a scrolling row (iPhone SE).
    private var toolRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 0) {
                ForEach(BeautifyTool.allCases, id: \.self) { tool in
                    toolButton(tool).frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal, LumoSpacing.cardMargin - 8)
            .frame(minWidth: CGFloat(BeautifyTool.allCases.count) * (EditorToolButton.size + 16))
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 8) {
                    ForEach(BeautifyTool.allCases, id: \.self) { toolButton($0) }
                }
                .padding(.horizontal, LumoSpacing.cardMargin + 4)
            }
        }
        .padding(.vertical, 2)
        .sensoryFeedback(.selection, trigger: session.beautifyTool)
    }

    private func toolButton(_ tool: BeautifyTool) -> some View {
        let changed = changed(tool)
        return EditorToolButton(title: tool.title, systemImage: tool.systemImage,
                                isSelected: enabled && session.beautifyTool == tool, isChanged: changed,
                                accessibilityValue: changed ? "changed" : "", identifier: "beautify.tool.\(tool.rawValue)") {
            session.beautifyTool = tool
        }
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
    }

    private func changed(_ tool: BeautifyTool) -> Bool {
        let face = session.selectedBeautify
        switch tool {
        case .presets: return (face.preset ?? .natural) != .none && face.preset != nil
        case .eyes: return face.leftEye != 0 || face.rightEye != 0
        default: return tool.sliders.contains { face[$0] != 0 }
        }
    }
}

/// Compact glass segmented control for Beautify's sub-tools (any number of options; iridescent selection).
struct SubToolPicker<Value: Hashable>: View {
    let options: [(Value, String)]
    @Binding var selection: Value

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.0) { value, title in
                let selected = value == selection
                Button { selection = value } label: {
                    Text(title)
                        .lumoStyle(.captionStrong)
                        .foregroundStyle(selected ? LumoColor.inkOnIridescent : LumoColor.textSecondary)
                        .lineLimit(1)
                        .padding(.horizontal, 10)
                        .frame(height: 24)
                        .background { if selected { IridescentPill() } }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            }
        }
        .padding(3)
        .glassBackground(cornerRadius: LumoRadius.pill)
        .sensoryFeedback(.selection, trigger: selection)
    }
}

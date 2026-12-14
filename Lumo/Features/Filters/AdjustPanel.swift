import SwiftUI

/// Adjust tool: the selected tool's slider (+ signed value), a "Reset" (all adjustments, one undo step) when anything
/// is set, and a horizontal row of round glass tool buttons (a dot marks tools that aren't 0).
struct AdjustPanel: View {
    let session: EditSession

    var body: some View {
        let tool = session.selectedAdjustTool
        // Same budget as the Filters panel (header 32 + slider 8 + 36 + 8 + tools 84), so the photo never jumps.
        VStack(spacing: 0) {
            header(tool)
            sliderRow(tool)
                .frame(height: EditorFilterPanel.sliderRow)
                .padding(.vertical, EditorFilterPanel.sliderPadding)
            AdjustToolRow(session: session)
                .frame(height: FilterStrip.thumbSize.height)
        }
        .frame(height: EditorFilterPanel.height, alignment: .top)
    }

    private func header(_ tool: AdjustTool) -> some View {
        HStack {
            Text(tool.title)
                .lumoStyle(.captionStrong)
                .foregroundStyle(LumoColor.textSecondary)
                .accessibilityIdentifier("editor.adjustTitle")
            Spacer()
            if session.state.hasAdjustments {
                Button("Reset") { session.resetAllAdjustments() }
                    .buttonStyle(.plain)
                    .lumoStyle(.captionStrong)
                    .foregroundStyle(LumoColor.textPrimary)
                    .padding(.horizontal, 10)
                    .frame(minHeight: CategoryBar.height)
                    .contentShape(Rectangle())
                    .accessibilityLabel("Reset all adjustments")
                    .accessibilityIdentifier("adjust.resetAll")
                    .transition(.opacity)
            }
        }
        .frame(height: CategoryBar.height)
        .padding(.leading, LumoSpacing.textMargin)
        .padding(.trailing, LumoSpacing.textMargin - 10)
        .animation(.easeOut(duration: 0.2), value: session.state.hasAdjustments)
    }

    private func sliderRow(_ tool: AdjustTool) -> some View {
        HStack(spacing: 12) {
            AdjustSlider(
                tool: tool,
                value: session.state[tool],
                onChange: { session.setAdjustment(tool, $0) },
                onRelease: { session.commit() },
                onReset: { session.resetAdjustment(tool) }
            )
            .id(tool)   // fresh drag/haptic state per tool
            Text(AdjustTool.label(session.state[tool]))
                .lumoStyle(.callout)
                .monospacedDigit()
                .foregroundStyle(LumoColor.textPrimary)
                .frame(width: 40, alignment: .trailing)
                .accessibilityIdentifier("editor.adjustValue")
        }
        .padding(.horizontal, LumoSpacing.textMargin)
    }
}

/// The scrolling tool buttons; keeps the selected one in view.
struct AdjustToolRow: View {
    let session: EditSession

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(AdjustTool.allCases, id: \.self) { tool in
                        AdjustToolButton(tool: tool, value: session.state[tool],
                                         isSelected: tool == session.selectedAdjustTool) {
                            session.selectedAdjustTool = tool
                        }
                        .id(tool)
                    }
                }
                .padding(.horizontal, LumoSpacing.cardMargin + 4)
                .padding(.vertical, 2)
            }
            .onAppear { proxy.scrollTo(session.selectedAdjustTool, anchor: .center) }
            .onChange(of: session.selectedAdjustTool) { _, tool in
                withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo(tool, anchor: .center) }
            }
        }
        .sensoryFeedback(.selection, trigger: session.selectedAdjustTool)
        .accessibilityIdentifier("editor.adjustTools")
    }
}

/// 48pt round glass button with the tool's symbol, its name below; iridescent ring when selected, a dot when ≠ 0.
struct AdjustToolButton: View {
    let tool: AdjustTool
    let value: Int
    let isSelected: Bool
    let action: () -> Void

    static let size: CGFloat = 48

    var body: some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: tool.systemImage)
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(isSelected ? LumoColor.textPrimary : LumoColor.textSecondary)
                    .frame(width: Self.size, height: Self.size)
                    .glassBackground(in: Circle(), strong: isSelected)
                    .overlay {
                        if isSelected { Circle().strokeBorder(LumoColor.iridescent, lineWidth: 2) }
                    }
                Text(tool.title)
                    .lumoStyle(isSelected ? .captionStrong : .caption)
                    .foregroundStyle(isSelected ? LumoColor.textPrimary : LumoColor.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Circle()
                    .fill(LumoColor.iridescent)
                    .frame(width: 5, height: 5)
                    .opacity(value == 0 ? 0 : 1)
            }
            .frame(width: Self.size + 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.15), value: isSelected)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tool.title)
        .accessibilityValue(value == 0 ? "0" : "\(AdjustTool.label(value)), changed")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("adjust.\(tool.rawValue)")
    }
}

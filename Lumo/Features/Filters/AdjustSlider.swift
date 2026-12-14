import SwiftUI

/// Adjust tool slider, same look as `IntensitySlider` (iridescent fill, white 24pt knob).
/// Bipolar (−100…+100): the fill grows from the centre either way, centre tick, haptic when crossing 0.
/// 0…100: fill from the left, haptics at 0 and 100. Double-tap resets to 0.
/// `onChange` fires live while dragging; `onRelease` once when the finger lifts (one undo step).
struct AdjustSlider: View {
    let tool: AdjustTool
    let value: Int
    let onChange: (Int) -> Void
    var onRelease: () -> Void = {}
    let onReset: () -> Void

    @State private var isDragging = false
    @State private var haptic = 0

    private let knob: CGFloat = 24
    private let track: CGFloat = 4

    private var lower: Double { Double(tool.range.lowerBound) }
    private var span: Double { Double(tool.range.upperBound - tool.range.lowerBound) }
    /// 0…1 position of `v` along the track.
    private func fraction(_ v: Int) -> CGFloat { CGFloat((Double(v) - lower) / span) }

    var body: some View {
        GeometryReader { geo in
            let usable = max(geo.size.width - knob, 1)
            let x = knob / 2 + usable * fraction(value)
            let origin = knob / 2 + usable * fraction(0)
            ZStack(alignment: .leading) {
                Capsule().fill(LumoColor.glassFillStrong).frame(height: track)
                Capsule().fill(LumoColor.iridescent)
                    .frame(width: max(abs(x - origin), value == 0 ? 0 : track), height: track)
                    .offset(x: min(x, origin))
                if tool.isBipolar {
                    Capsule().fill(LumoColor.textTertiary).frame(width: 2, height: 10).offset(x: origin - 1)
                }
                Circle()
                    .fill(LumoColor.textPrimary)
                    .frame(width: knob, height: knob)
                    .scaleEffect(isDragging ? 1.12 : 1)
                    .floatingShadow()
                    .offset(x: x - knob / 2)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        isDragging = true
                        update(to: lower + span * Double((drag.location.x - knob / 2) / usable))
                    }
                    .onEnded { _ in
                        isDragging = false
                        onRelease()
                    }
            )
            .simultaneousGesture(TapGesture(count: 2).onEnded {
                onReset()
                haptic += 1
            })
        }
        .frame(minHeight: 36, maxHeight: LumoMetrics.minTapTarget)
        .animation(.spring(response: 0.25, dampingFraction: 0.7), value: isDragging)
        .sensoryFeedback(.impact(weight: .light), trigger: haptic)
        .accessibilityElement()
        .accessibilityLabel(tool.title)
        .accessibilityValue(AdjustTool.label(value))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: update(to: Double(value + 5))
            case .decrement: update(to: Double(value - 5))
            @unknown default: break
            }
            onRelease()
        }
        .accessibilityIdentifier("editor.adjustSlider")
    }

    private func update(to raw: Double) {
        let new = min(max(Int(raw.rounded()), tool.range.lowerBound), tool.range.upperBound)
        guard new != value else { return }
        let marks = tool.isBipolar ? [0] : [tool.range.lowerBound, tool.range.upperBound]
        if marks.contains(where: { (value < $0 && new >= $0) || (value > $0 && new <= $0) }) { haptic += 1 }
        onChange(new)
    }
}

#if DEBUG
#Preview("Adjust slider") {
    struct Demo: View {
        @State var exposure = 24
        @State var grain = 40
        var body: some View {
            VStack(spacing: 24) {
                AdjustSlider(tool: .exposure, value: exposure, onChange: { exposure = $0 }, onReset: { exposure = 0 })
                AdjustSlider(tool: .grain, value: grain, onChange: { grain = $0 }, onReset: { grain = 0 })
            }
            .padding()
            .frame(maxHeight: .infinity)
            .background(LumoColor.background)
        }
    }
    return Demo()
}
#endif

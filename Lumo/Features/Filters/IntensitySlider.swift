import SwiftUI

/// 0–100 % filter intensity: iridescent filled track, white 24pt knob, a tick at the filter's default.
/// Light haptic when crossing 0, 100 or the default; double-tap resets to the default.
/// `onChange` fires live while dragging; `onRelease` once when the finger lifts (one undo step).
struct IntensitySlider: View {
    let value: Double
    let defaultValue: Double
    let onChange: (Double) -> Void
    var onRelease: () -> Void = {}
    let onReset: () -> Void

    @State private var isDragging = false
    @State private var haptic = 0

    private let knob: CGFloat = 24
    private let track: CGFloat = 4

    var body: some View {
        GeometryReader { geo in
            let usable = max(geo.size.width - knob, 1)
            let x = knob / 2 + usable * value
            ZStack(alignment: .leading) {
                Capsule().fill(LumoColor.glassFillStrong).frame(height: track)
                Capsule().fill(LumoColor.iridescent).frame(width: max(x, track), height: track)
                Circle().fill(LumoColor.textTertiary).frame(width: 4, height: 4)
                    .offset(x: knob / 2 + usable * defaultValue - 2)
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
                        update(to: Double((drag.location.x - knob / 2) / usable))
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
        .accessibilityLabel("Intensity")
        .accessibilityValue("\(Self.percent(value)) percent")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: update(to: value + 0.05)
            case .decrement: update(to: value - 0.05)
            @unknown default: break
            }
            onRelease()
        }
        .accessibilityIdentifier("editor.intensity")
    }

    static func percent(_ v: Double) -> Int { Int((v * 100).rounded()) }

    private func update(to raw: Double) {
        let new = min(max((raw * 100).rounded() / 100, 0), 1)
        guard new != value else { return }
        if [0, defaultValue, 1].contains(where: { (value < $0 && new >= $0) || (value > $0 && new <= $0) }) { haptic += 1 }
        onChange(new)
    }
}

#if DEBUG
#Preview("Intensity slider") {
    struct Demo: View {
        @State var value = 0.8
        var body: some View {
            HStack {
                IntensitySlider(value: value, defaultValue: 0.8, onChange: { value = $0 }, onReset: { value = 0.8 })
                Text("\(IntensitySlider.percent(value))").lumoStyle(.callout).monospacedDigit()
            }
            .padding()
            .frame(maxHeight: .infinity)
            .background(LumoColor.background)
        }
    }
    return Demo()
}
#endif

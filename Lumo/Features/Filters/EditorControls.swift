import SwiftUI

/// Filter Lab's HOLD pill (the editor uses press-on-photo + `CompareIconButton`). Press-and-hold shows the original; while held the label reads "Original" on the selected (strong) glass.
/// `forced` keeps it held (DEBUG `-holdCompare`).
struct HoldCompareButton: View {
    @Binding var isHolding: Bool
    var forced = false
    var title = "Hold"
    var heldTitle = "Original"

    private var held: Bool { isHolding || forced }

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: held ? "photo" : "rectangle.righthalf.inset.filled")
                .font(.system(size: 14, weight: .semibold))
            Text(held ? heldTitle : title).lumoStyle(.caption)
        }
        .foregroundStyle(LumoColor.textPrimary)
        .padding(.horizontal, 14)
        .frame(height: 36)
        .glassBackground(cornerRadius: LumoRadius.pill, strong: held)
        .animation(.easeOut(duration: 0.12), value: held)
        .contentShape(Capsule())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in if !isHolding { isHolding = true } }
                .onEnded { _ in isHolding = false }
        )
        .sensoryFeedback(.selection, trigger: isHolding)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Hold to compare with original")
        .accessibilityValue(held ? "Showing original" : "")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("editor.hold")
    }
}

/// Top-bar compare button (40pt glass circle): press and hold shows the original, release restores the edit.
/// DEBUG `-peekHold <s>` keeps it showing that long after release (UI tests).
struct CompareIconButton: View {
    @Binding var isHolding: Bool
    var forced = false

    static let size: CGFloat = 40

    private var held: Bool { isHolding || forced }

    var body: some View {
        Image(systemName: "square.split.2x1")
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(LumoColor.textPrimary)
            .frame(width: Self.size, height: Self.size)
            .glassBackground(in: Circle(), strong: held)
            .contentShape(Circle().inset(by: -(LumoMetrics.minTapTarget - Self.size) / 2))
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in if !isHolding { isHolding = true } }
                    .onEnded { _ in release() }
            )
            .animation(.easeOut(duration: 0.12), value: held)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Hold to compare with original")
            .accessibilityValue(held ? "Showing original" : "")
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("editor.compare")
    }

    private func release() {
        if let hold = DebugLaunch.peekHold {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(hold))
                isHolding = false
            }
        } else {
            isHolding = false
        }
    }
}

/// Placeholder panel for tools that aren't built yet (Adjust → step 6, Beautify later).
struct ComingSoonPanel: View {
    let title: String
    let systemImage: String
    let message: String

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: systemImage)
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(LumoColor.iridescent)
            Text(title).lumoStyle(.headline).foregroundStyle(LumoColor.textPrimary)
            InfoChip(title: "Coming soon", systemImage: "sparkle")
            Text(message)
                .lumoStyle(.caption)
                .foregroundStyle(LumoColor.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .glassBackground(cornerRadius: LumoRadius.card)
        .padding(.horizontal, LumoSpacing.cardMargin)
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("editor.comingSoon")
    }
}

/// "Discard your edits?" confirmation (glass sheet).
struct DiscardEditsSheet: View {
    let onDiscard: () -> Void
    let onKeepEditing: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Text("Discard your edits?")
                .lumoStyle(.title)
                .foregroundStyle(LumoColor.textPrimary)
                .accessibilityIdentifier("discard.title")
            Text("Your filter changes to this photo will be lost.")
                .lumoStyle(.body)
                .foregroundStyle(LumoColor.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.bottom, 8)
            DestructiveButton(title: "Discard", action: onDiscard)
                .accessibilityIdentifier("discard.discard")
            GlassButton(title: "Keep editing", action: onKeepEditing)
                .accessibilityIdentifier("discard.keep")
        }
        .padding(.horizontal, LumoSpacing.textMargin)
        .padding(.top, 28)
        .frame(maxHeight: .infinity, alignment: .top)
        .lumoSheet(height: 300)
    }
}

#if DEBUG
#Preview("Editor controls") {
    VStack(spacing: 20) {
        HoldCompareButton(isHolding: .constant(false))
        HoldCompareButton(isHolding: .constant(true))
        HStack { CompareIconButton(isHolding: .constant(false)); CompareIconButton(isHolding: .constant(true)) }
        ComingSoonPanel(title: "Adjust", systemImage: "slider.horizontal.3", message: "Light, colour and detail.")
            .frame(height: 220)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(LumoColor.background)
}
#endif

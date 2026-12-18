import SwiftUI

// MARK: - Shared press style

/// Scales the label to 0.97 while pressed.
struct PressableButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.spring(response: 0.25, dampingFraction: 0.7), value: configuration.isPressed)
    }
}

private struct ButtonLabel: View {
    let title: String
    let systemImage: String?

    var body: some View {
        HStack(spacing: 8) {
            if let systemImage {
                Image(systemName: systemImage).font(.system(size: 15, weight: .semibold))
            }
            Text(title).lumoStyle(.button)
        }
        .lineLimit(1)
    }
}

private extension View {
    func buttonFrame(fullWidth: Bool, height: CGFloat = LumoMetrics.buttonHeight) -> some View {
        padding(.horizontal, height < LumoMetrics.buttonHeight ? 18 : 24)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .frame(height: height)
            .contentShape(Capsule())
    }
}

// MARK: - Primary (iridescent)

struct PrimaryButton: View {
    let title: String
    var systemImage: String? = nil
    var fullWidth: Bool = true
    var height: CGFloat = LumoMetrics.buttonHeight
    /// Shows a spinner in place of the label (the button keeps its size and stays bright).
    var isLoading: Bool = false
    /// While loading: a spinner AND this text ("Loading photo… 40%") instead of the spinner alone.
    var loadingTitle: String? = nil
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            ButtonLabel(title: title, systemImage: systemImage)
                .opacity(isLoading ? 0 : 1)
                .overlay {
                    if isLoading, let loadingTitle {
                        HStack(spacing: 8) {
                            ProgressView().tint(LumoColor.inkOnIridescent)
                            Text(loadingTitle).lumoStyle(.button).monospacedDigit().lineLimit(1)
                        }
                    } else if isLoading {
                        ProgressView().tint(LumoColor.inkOnIridescent)
                    }
                }
                .foregroundStyle(LumoColor.inkOnIridescent)
                .buttonFrame(fullWidth: fullWidth, height: height)
                .background(Capsule(style: .continuous).fill(LumoColor.iridescent))
                .iridescentGlow(isEnabled || isLoading ? 0.25 : 0, radius: 18, y: 8)
                .opacity(isEnabled || isLoading ? 1 : 0.4)
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(isLoading)
        .accessibilityValue(isLoading ? (loadingTitle ?? "Loading") : "")
    }
}

// MARK: - White

struct WhiteButton: View {
    let title: String
    var systemImage: String? = nil
    var fullWidth: Bool = true
    var height: CGFloat = LumoMetrics.buttonHeight
    /// Shows a spinner in place of the label (the button keeps its size).
    var isLoading: Bool = false
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            ButtonLabel(title: title, systemImage: systemImage)
                .opacity(isLoading ? 0 : 1)
                .overlay { if isLoading { ProgressView().tint(LumoColor.inkOnIridescent) } }
                .foregroundStyle(LumoColor.inkOnIridescent)
                .buttonFrame(fullWidth: fullWidth, height: height)
                .background(Capsule(style: .continuous).fill(LumoColor.textPrimary))
                .opacity(isEnabled || isLoading ? 1 : 0.4)
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(isLoading)
    }
}

// MARK: - Destructive

/// Red-tinted capsule for irreversible actions ("Discard").
struct DestructiveButton: View {
    let title: String
    var systemImage: String? = nil
    var fullWidth: Bool = true
    /// Solid red with white text (confirmations); otherwise a red-tinted outline.
    var solid: Bool = false
    let action: () -> Void

    var body: some View {
        Button(role: .destructive, action: action) {
            ButtonLabel(title: title, systemImage: systemImage)
                .foregroundStyle(solid ? LumoColor.textPrimary : LumoColor.destructiveText)
                .buttonFrame(fullWidth: fullWidth)
                .background(Capsule(style: .continuous).fill(solid ? LumoColor.destructive : LumoColor.destructiveTint))
                .overlay(Capsule(style: .continuous).strokeBorder(LumoColor.destructive.opacity(solid ? 0 : 0.35), lineWidth: 1))
        }
        .buttonStyle(PressableButtonStyle())
    }
}

// MARK: - Glass

struct GlassButton: View {
    let title: String
    var systemImage: String? = nil
    var fullWidth: Bool = true
    var height: CGFloat = LumoMetrics.buttonHeight
    let action: () -> Void

    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            GlassButtonLabel(title: title, systemImage: systemImage, fullWidth: fullWidth, height: height)
                .opacity(isEnabled ? 1 : 0.4)
        }
        .buttonStyle(PressableButtonStyle())
    }
}

/// The look of `GlassButton`, for controls that bring their own action (e.g. `ShareLink`).
struct GlassButtonLabel: View {
    let title: String
    var systemImage: String? = nil
    var fullWidth: Bool = true
    var height: CGFloat = LumoMetrics.buttonHeight

    var body: some View {
        ButtonLabel(title: title, systemImage: systemImage)
            .foregroundStyle(LumoColor.textPrimary)
            .buttonFrame(fullWidth: fullWidth, height: height)
            .glassBackground(cornerRadius: LumoRadius.pill)
            .overlay(Capsule(style: .continuous).strokeBorder(LumoColor.glassStroke, lineWidth: 1))
    }
}

/// Plain text button (secondary actions such as "Choose another").
struct TextLinkButton: View {
    let title: String
    var systemImage: String? = nil
    /// Lilac and semibold (the suggested next step, e.g. "Try another look").
    var accent: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let systemImage {
                    Image(systemName: systemImage).font(.system(size: 13, weight: .semibold))
                }
                Text(title).lumoStyle(accent ? .button : .callout)
            }
            .foregroundStyle(accent ? LumoColor.iridescentLilac : LumoColor.textSecondary)
            .padding(.horizontal, 12)
            .frame(minHeight: LumoMetrics.minTapTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableButtonStyle())
    }
}

/// Circular icon-only glass button (min 44×44).
struct GlassIconButton: View {
    let systemImage: String
    let accessibilityLabel: String
    var size: CGFloat = LumoMetrics.minTapTarget
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: size < LumoMetrics.minTapTarget ? 15 : 17, weight: .semibold))
                .foregroundStyle(LumoColor.textPrimary)
                .frame(width: size, height: size)
                .glassBackground(in: Circle())
                // Smaller than 44pt (editor top bar): the tap area still reaches 44pt.
                .contentShape(Circle().inset(by: -max(LumoMetrics.minTapTarget - size, 0) / 2))
        }
        .buttonStyle(PressableButtonStyle())
        .accessibilityLabel(accessibilityLabel)
    }
}

#if DEBUG
#Preview("Buttons") {
    VStack(spacing: 14) {
        PrimaryButton(title: "Generate", systemImage: "sparkles") {}
        PrimaryButton(title: "Disabled") {}.disabled(true)
        PrimaryButton(title: "Loading", isLoading: true) {}
        PrimaryButton(title: "Try it →", fullWidth: false, height: 46) {}
        WhiteButton(title: "Continue") {}
        HStack {
            WhiteButton(title: "Save", fullWidth: false, height: 42) {}
            WhiteButton(title: "Save", fullWidth: false, height: 42, isLoading: true) {}
        }
        DestructiveButton(title: "Discard") {}
        DestructiveButton(title: "Clear history", solid: true) {}
        GlassButton(title: "Choose photo", systemImage: "photo") {}
        TextLinkButton(title: "Choose another") {}
        TextLinkButton(title: "Try another look", accent: true) {}
        HStack {
            GlassButton(title: "Compact", fullWidth: false) {}
            GlassIconButton(systemImage: "xmark", accessibilityLabel: "Close") {}
            GlassIconButton(systemImage: "gearshape", accessibilityLabel: "Settings") {}
            GlassIconButton(systemImage: "arrow.uturn.backward", accessibilityLabel: "Undo", size: 40) {}
        }
    }
    .padding(LumoSpacing.cardMargin)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(LumoColor.background)
}
#endif

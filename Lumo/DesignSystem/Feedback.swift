import SwiftUI

// MARK: - Info chip

/// Small non-interactive glass capsule ("Template", "1 credit").
struct InfoChip: View {
    let title: String
    var systemImage: String? = nil

    var body: some View {
        HStack(spacing: 5) {
            if let systemImage {
                Image(systemName: systemImage).font(.system(size: 11, weight: .semibold))
            }
            Text(title).lumoStyle(.callout)
        }
        .foregroundStyle(LumoColor.textPrimary)
        .padding(.horizontal, 12)
        .frame(height: 30)
        .glassBackground(cornerRadius: LumoRadius.pill)
        .overlay(Capsule(style: .continuous).strokeBorder(LumoColor.glassStroke, lineWidth: 1))
    }
}

// MARK: - Toast

/// A short glass message, optionally with one action ("Open Settings").
struct ToastMessage: Equatable, Identifiable {
    let id = UUID()
    let text: String
    var systemImage: String? = nil
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
}

struct GlassToast: View {
    let message: ToastMessage

    var body: some View {
        HStack(spacing: 10) {
            if let systemImage = message.systemImage {
                Image(systemName: systemImage).font(.system(size: 15, weight: .semibold))
            }
            Text(message.text).lumoStyle(.callout)
            if let title = message.actionTitle, let action = message.action {
                Button(title, action: action)
                    .font(LumoTextStyle.callout.font)
                    .foregroundStyle(LumoColor.iridescentCyan)
                    .padding(.leading, 4)
            }
        }
        .foregroundStyle(LumoColor.textPrimary)
        .padding(.horizontal, 18)
        .frame(minHeight: 48)
        .glassBackground(cornerRadius: LumoRadius.pill, strong: true)
        .floatingShadow()
        .accessibilityElement(children: .combine)
    }
}

extension View {
    /// Shows `message` as a toast at the top for `duration` seconds (longer when it has an action).
    func lumoToast(_ message: Binding<ToastMessage?>, duration: TimeInterval = 2.2) -> some View {
        overlay(alignment: .top) {
            if let current = message.wrappedValue {
                GlassToast(message: current)
                    .padding(.top, 8)
                    .padding(.horizontal, LumoSpacing.textMargin)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .task(id: current.id) {
                        UIAccessibility.post(notification: .announcement, argument: current.text)
                        try? await Task.sleep(for: .seconds(current.action == nil ? duration : duration * 2))
                        guard !Task.isCancelled, message.wrappedValue?.id == current.id else { return }
                        withAnimation(.easeInOut(duration: 0.25)) { message.wrappedValue = nil }
                    }
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: message.wrappedValue)
    }
}

#if DEBUG
#Preview("Feedback") {
    VStack(spacing: 16) {
        HStack {
            InfoChip(title: "Template")
            InfoChip(title: "1 credit", systemImage: "sparkle")
        }
        GlassToast(message: ToastMessage(text: "Saved to Photos", systemImage: "checkmark.circle.fill"))
        GlassToast(message: ToastMessage(text: "Photos access is off", actionTitle: "Settings", action: {}))
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(LumoColor.background)
}
#endif

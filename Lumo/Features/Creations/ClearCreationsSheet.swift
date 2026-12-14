import SwiftUI

/// "Clear all history?" confirmation (dark sheet, like the discard sheet). In-progress creations stay.
struct ClearCreationsSheet: View {
    let onClear: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            SheetIcon(systemImage: "trash", destructive: true)
                .padding(.bottom, 6)
            Text("Clear all history?")
                .lumoStyle(.title)
                .foregroundStyle(LumoColor.textPrimary)
                .accessibilityIdentifier("clear.title")
            Text("This deletes your creation history and any results still stored online. Photos you've saved to your Photos app stay there. Creations in progress will still finish.")
                .lumoStyle(.body)
                .foregroundStyle(LumoColor.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 8)
            DestructiveButton(title: "Clear history", solid: true, action: onClear)
                .accessibilityIdentifier("clear.confirm")
            GlassButton(title: "Cancel", action: onCancel)
                .accessibilityIdentifier("clear.cancel")
        }
        .padding(.horizontal, LumoSpacing.textMargin)
        .padding(.top, 34)
        .frame(maxHeight: .infinity, alignment: .top)
        .lumoSheet(height: 400)
    }
}

#if DEBUG
#Preview {
    Color.black.sheet(isPresented: .constant(true)) { ClearCreationsSheet(onClear: {}, onCancel: {}) }
}
#endif

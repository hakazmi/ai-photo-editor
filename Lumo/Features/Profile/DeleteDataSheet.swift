import SwiftUI

/// "Delete all your data?" confirmation (dark sheet, like Clear all).
struct DeleteDataSheet: View {
    let onDelete: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            SheetIcon(systemImage: "trash", destructive: true)
                .padding(.bottom, 6)
            Text("Delete all your data?")
                .lumoStyle(.title)
                .foregroundStyle(LumoColor.textPrimary)
                .accessibilityIdentifier("delete.title")
            Text("This removes your creations, favourites and settings from this phone and deletes any results stored online. Your plan and purchased credits stay with your Apple ID.")
                .lumoStyle(.body)
                .foregroundStyle(LumoColor.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 8)
            DestructiveButton(title: "Delete everything", solid: true, action: onDelete)
                .accessibilityIdentifier("delete.confirm")
            GlassButton(title: "Cancel", action: onCancel)
                .accessibilityIdentifier("delete.cancel")
        }
        .padding(.horizontal, LumoSpacing.textMargin)
        .padding(.top, 34)
        .frame(maxHeight: .infinity, alignment: .top)
        .lumoSheet(height: 410)
    }
}

#if DEBUG
#Preview {
    Color.black.sheet(isPresented: .constant(true)) { DeleteDataSheet(onDelete: {}, onCancel: {}) }
}
#endif

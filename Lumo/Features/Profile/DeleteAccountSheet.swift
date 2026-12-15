import SwiftUI

/// "Delete your account?" confirmation (dark sheet, like Delete my data). The confirm button shows a spinner while
/// the server deletes the account.
struct DeleteAccountSheet: View {
    let isDeleting: Bool
    let onDelete: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            SheetIcon(systemImage: "person.crop.circle.badge.xmark", destructive: true)
                .padding(.bottom, 6)
            Text("Delete your account?")
                .lumoStyle(.title)
                .foregroundStyle(LumoColor.textPrimary)
                .accessibilityIdentifier("deleteAccount.title")
            Text("This deletes your account, its credits and plan, and every result stored online, and removes your creations from this phone. You'll start again as a new guest. This can't be undone.")
                .lumoStyle(.body)
                .foregroundStyle(LumoColor.textSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 8)
            DestructiveButton(title: isDeleting ? "Deleting…" : "Delete account", solid: true, action: onDelete)
                .disabled(isDeleting)
                .accessibilityIdentifier("deleteAccount.confirm")
            GlassButton(title: "Cancel", action: onCancel)
                .disabled(isDeleting)
                .accessibilityIdentifier("deleteAccount.cancel")
        }
        .padding(.horizontal, LumoSpacing.textMargin)
        .padding(.top, 34)
        .frame(maxHeight: .infinity, alignment: .top)
        .lumoSheet(height: 430)
        .interactiveDismissDisabled(isDeleting)
    }
}

#if DEBUG
#Preview {
    Color.black.sheet(isPresented: .constant(true)) { DeleteAccountSheet(isDeleting: false, onDelete: {}, onCancel: {}) }
}
#endif

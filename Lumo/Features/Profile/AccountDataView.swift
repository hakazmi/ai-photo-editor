import SwiftUI

/// Profile → Settings → "Account & data": what happens to your data, Delete my data and Delete account (the same
/// actions and confirmations they had on Profile; only their place changed).
struct AccountDataView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(RevenueCatPurchases.self) private var store
    @Environment(JobStore.self) private var jobs
    @Environment(BackendSession.self) private var backend
    @Environment(CreditStore.self) private var credits

    @State private var toast: ToastMessage?
    @State private var isShowingDelete = DebugLaunch.flag("deleteSheet")
    @State private var isShowingDeleteAccount = DebugLaunch.flag("deleteAccountSheet")
    @State private var isDeletingAccount = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    GlassIconButton(systemImage: "chevron.left", accessibilityLabel: "Back") { dismiss() }
                        .accessibilityIdentifier("accountData.back")
                    Text("Account & data")
                        .lumoStyle(.title)
                        .foregroundStyle(LumoColor.textPrimary)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("accountData.title")
                }
                .padding(.bottom, 6)

                section("Your data")
                Text("Your photo is deleted from our servers right after processing. Results are kept there for \(AppConfig.retentionText) so they reach your phone, then deleted. Created images are saved only on your phone.")
                    .lumoStyle(.body)
                    .foregroundStyle(LumoColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: LumoRadius.card, style: .continuous).fill(LumoColor.groupedFill))
                    .overlay(RoundedRectangle(cornerRadius: LumoRadius.card, style: .continuous)
                        .strokeBorder(LumoColor.glassStroke, lineWidth: 1))
                    .accessibilityIdentifier("accountData.privacyNote")

                DestructiveButton(title: "Delete my data") { isShowingDelete = true }
                    .accessibilityIdentifier("profile.deleteData")
                    .padding(.top, 12)

                if credits.hasOrHadPlan {   // has or had a plan: the subscription outlives the account
                    VStack(alignment: .leading, spacing: 6) {
                        note("Deleting your account does not cancel an App Store subscription. Cancel it first in Manage subscription.")
                        Button("Manage subscription") { Task { await store.manageSubscriptions() } }
                            .font(LumoTextStyle.headline.font)
                            .foregroundStyle(LumoColor.textPrimary)
                            .underline()
                            .frame(minHeight: LumoMetrics.minTapTarget)
                            .contentShape(Rectangle())
                            .padding(.horizontal, 4)
                            .accessibilityHint("Opens Apple's subscription settings")
                            .accessibilityIdentifier("accountData.manage")
                    }
                    .padding(.top, 12)
                }
                DestructiveButton(title: "Delete account") { isShowingDeleteAccount = true }
                    .accessibilityIdentifier("profile.deleteAccount")
            }
            .padding(.horizontal, LumoSpacing.textMargin - 4)
            .padding(.top, 24)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
        .background(LumoColor.background.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .lumoToast($toast)
        .sheet(isPresented: $isShowingDelete) {
            DeleteDataSheet(onDelete: deleteData, onCancel: { isShowingDelete = false })
        }
        .sheet(isPresented: $isShowingDeleteAccount) {
            DeleteAccountSheet(isDeleting: isDeletingAccount, onDelete: deleteAccount,
                               onCancel: { isShowingDeleteAccount = false })
        }
    }

    private func section(_ title: String) -> some View {
        Text(title)
            .lumoStyle(.sectionTitle)
            .foregroundStyle(LumoColor.textPrimary)
            .accessibilityAddTraits(.isHeader)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .lumoStyle(.subhead)
            .foregroundStyle(LumoColor.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 4)
    }

    private func deleteData() {
        isShowingDelete = false
        AccountData.deleteMyData(jobs: jobs)
        toast = ToastMessage(text: "Your data was deleted", systemImage: "checkmark.circle.fill")
    }

    /// `DELETE /v1/account`, then this phone's creations and pending jobs go, and a new guest starts.
    private func deleteAccount() {
        isDeletingAccount = true
        Task {
            defer { isDeletingAccount = false }
            do {
                try await backend.deleteAccount(jobs: jobs)
                isShowingDeleteAccount = false
                toast = ToastMessage(text: "Your account was deleted", systemImage: "checkmark.circle.fill")
            } catch {
                isShowingDeleteAccount = false
                toast = ToastMessage(text: "Couldn't delete your account. Try again.", systemImage: "wifi.exclamationmark")
            }
        }
    }
}

#if DEBUG
#Preview {
    NavigationStack { AccountDataView() }
        .previewStores()
}
#endif

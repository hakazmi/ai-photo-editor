import SwiftData
import SwiftUI

/// Profile (sheet from the avatar on AI Create): guest card, credits (from the server with the live backend), recent
/// creations, privacy note, settings, Delete my data and Delete account.
struct ProfileView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(AppRouter.self) private var router
    @Environment(CreditStore.self) private var credits
    @Environment(PurchaseStore.self) private var purchases
    @Environment(JobStore.self) private var jobs
    @Environment(BackendSession.self) private var backend
    @Query(sort: \Creation.createdAt, order: .reverse) private var creations: [Creation]

    @State private var toast: ToastMessage?
    @State private var page: WebPage?
    @State private var purchaseRoute: PurchaseRoute?
    @State private var isRestoring = false
    @State private var isShowingDelete = DebugLaunch.flag("deleteSheet")
    @State private var isShowingDeleteAccount = DebugLaunch.flag("deleteAccountSheet")
    @State private var isDeletingAccount = false
    @State private var isShowingSignOut = DebugLaunch.flag("signOutSheet")
    @State private var isShowingPrivacy = DebugLaunch.flag("privacySheet")

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Profile")
                        .lumoStyle(.display)
                        .foregroundStyle(LumoColor.textPrimary)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    GlassIconButton(systemImage: "xmark", accessibilityLabel: "Close") { dismiss() }
                        .accessibilityIdentifier("profile.close")
                }
                .padding(.bottom, 6)

                switch backend.account {
                case .guest:
                    GuestCard { outcome in
                        if outcome == .signedIn { toast = .signedIn } else if outcome == .failed { toast = .signInFailed }
                    }
                case .apple(let name, let email):
                    SignedInCard(name: name, email: email) { isShowingSignOut = true }
                }
                CreditsCard(onGetMore: { purchaseRoute = credits.gateRoute })
                if !creations.isEmpty {
                    RecentCreationsSection(creations: Array(creations.prefix(3))) {
                        dismiss()
                        router.selection = .creations
                    }
                    .padding(.top, 8)
                }
                Text("Your photo is deleted from our servers right after processing. Results are kept there for \(AppConfig.retentionText) so they reach your phone, then deleted. Created images are saved only on your phone.")
                    .lumoStyle(.subhead)
                    .foregroundStyle(LumoColor.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
                    .accessibilityIdentifier("profile.privacyNote")
                Text("Settings")
                    .lumoStyle(.sectionTitle)
                    .foregroundStyle(LumoColor.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, 12)
                SettingsList(isRestoring: isRestoring, action: perform)
                DestructiveButton(title: SettingsList.Row.deleteData.title) { perform(.deleteData) }
                    .accessibilityIdentifier("profile.\(SettingsList.Row.deleteData.rawValue)")
                    .padding(.top, 4)
                DestructiveButton(title: "Delete account") { isShowingDeleteAccount = true }
                    .accessibilityIdentifier("profile.deleteAccount")
                Text("\(AppConfig.appName) · Version \(AppConfig.version())")
                    .lumoStyle(.subhead)
                    .foregroundStyle(LumoColor.textTertiary)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 4)
                    .accessibilityIdentifier("profile.version")
            }
            .padding(.horizontal, LumoSpacing.textMargin - 4)
            .padding(.top, 24)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
        .lumoToast($toast)
        .safariSheet($page)
        .purchaseFlow($purchaseRoute)
        .sheet(isPresented: $isShowingDelete) {
            DeleteDataSheet(onDelete: deleteData, onCancel: { isShowingDelete = false })
        }
        .sheet(isPresented: $isShowingDeleteAccount) {
            DeleteAccountSheet(isDeleting: isDeletingAccount, onDelete: deleteAccount,
                               onCancel: { isShowingDeleteAccount = false })
        }
        .sessionExpiredPrompt()   // Profile is a sheet: the root can't present over it
        .sheet(isPresented: $isShowingPrivacy) {
            AIPrivacySheet(onClose: { isShowingPrivacy = false })
        }
        .sheet(isPresented: $isShowingSignOut) {
            SignOutSheet(onSignOut: signOut, onCancel: { isShowingSignOut = false })
        }
    }

    /// Sign out: this phone's copy of the cloud creations and pending jobs go, then a new guest starts.
    private func signOut() {
        isShowingSignOut = false
        Task {
            await backend.signOut()
            toast = ToastMessage(text: "Signed out", systemImage: "checkmark.circle.fill")
        }
    }

    private func perform(_ row: SettingsList.Row) {
        switch row {
        case .restore: restore()
        case .manageSubscription: openURL(AppConfig.manageSubscriptionsURL)
        case .support: AppConfig.supportMailURL.map { openURL($0) }
        case .privacy: isShowingPrivacy = true
        case .terms: page = .terms
        case .deleteData: isShowingDelete = true
        }
    }

    private func restore() {
        isRestoring = true
        Task {
            defer { isRestoring = false }
            do {
                let restored = try await purchases.restore()
                toast = ToastMessage(text: restored ? "Purchases restored" : "Nothing to restore",
                                     systemImage: restored ? "checkmark.circle.fill" : nil)
            } catch {
                toast = ToastMessage(text: error.localizedDescription, systemImage: "exclamationmark.circle")
            }
        }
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
    ProfileView()
        .background(LumoColor.background)
        .previewStores()
}
#endif

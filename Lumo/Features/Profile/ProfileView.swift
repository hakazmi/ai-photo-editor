import SwiftData
import SwiftUI

/// Profile (sheet from the avatar on AI Create): guest card, credits (from the server with the live backend) and
/// settings (Privacy / Terms of use = the website in Safari, Help & support = `SupportSheet`); Settings → Account & data
/// (`AccountDataView`) holds the retention note, AI photo consent, Delete my data and Delete account.
struct ProfileView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(CreditStore.self) private var credits
    @Environment(RevenueCatPurchases.self) private var store
    @Environment(BackendSession.self) private var backend

    @State private var toast: ToastMessage?
    @State private var page: WebPage?
    @State private var purchaseRoute: PurchaseRoute?
    @State private var isRestoring = false
    /// DEBUG `-accountData` (or `-deleteSheet` / `-deleteAccountSheet` / `-privacySheet`) opens Account & data.
    @State private var isShowingAccountData = DebugLaunch.flag("accountData") || DebugLaunch.flag("deleteSheet")
        || DebugLaunch.flag("deleteAccountSheet") || DebugLaunch.flag("privacySheet")
    @State private var isShowingSignOut = DebugLaunch.flag("signOutSheet")
    /// DEBUG `-supportSheet` (or `-supportPage`: the sheet with the support page open).
    @State private var isShowingSupport = DebugLaunch.flag("supportSheet") || DebugLaunch.flag("supportPage")

    var body: some View {
        NavigationStack {
            content
                .toolbar(.hidden, for: .navigationBar)
                .navigationDestination(isPresented: $isShowingAccountData) { AccountDataView() }
        }
    }

    private var content: some View {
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
                Text("Settings")
                    .lumoStyle(.sectionTitle)
                    .foregroundStyle(LumoColor.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, 12)
                SettingsList(isRestoring: isRestoring, action: perform)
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
        .background(LumoColor.background.ignoresSafeArea())
        .lumoToast($toast)
        .safariSheet($page)
        .purchaseFlow($purchaseRoute)
        .sessionExpiredPrompt()   // Profile is a sheet: the root can't present over it
        .sheet(isPresented: $isShowingSupport) {
            SupportSheet(onClose: { isShowingSupport = false })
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
        case .manageSubscription: Task { await store.manageSubscriptions() }
        case .support: isShowingSupport = true
        case .privacy: page = .privacy
        case .terms: page = .terms
        case .accountData: isShowingAccountData = true
        }
    }

    private func restore() {
        isRestoring = true
        Task {
            defer { isRestoring = false }
            await store.restore()
            switch store.status {
            case .info(let text)?:
                toast = ToastMessage(text: text, systemImage: text == "Purchases restored" ? "checkmark.circle.fill" : nil)
            case .error(let text)?:
                toast = ToastMessage(text: text, systemImage: "exclamationmark.circle")
            default: break
            }
            store.status = nil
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

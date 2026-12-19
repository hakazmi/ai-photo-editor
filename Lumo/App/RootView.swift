import SwiftData
import SwiftUI

/// App shell: the selected tab's screen full-screen, with the floating tab bar on top.
struct RootView: View {
    @State private var aiCreateModel: AICreateModel = {
        // Plain launches restore the saved gender filter (All when never chosen); DEBUG `-screen` launches start from
        // `-gender` and don't save.
        guard DebugLaunch.screen != nil else {
            return AICreateModel(looks: CatalogStore.shared.looks, preference: HomeGenderPreference())
        }
        let model = AICreateModel(looks: CatalogStore.shared.looks)
        model.selectedType = DebugLaunch.initialLookType
        model.selectedGender = DebugLaunch.initialGender
        return model
    }()
    @State private var router = AppRouter(selection: DebugLaunch.initialTab, homePath: DebugLaunch.initialHomePath)
    @State private var credits: CreditStore
    @State private var jobs: JobStore
    @State private var backend: BackendSession
    /// AI consent (asked before the first photo is sent; the sheet shows while a request is waiting).
    @State private var consent: AIConsent
    /// Purchases: RevenueCat (live; configured with the Supabase user id once auth is ready) or the mock store.
    @State private var revenueCat: RevenueCatPurchases
    /// First launch: onboarding, then the paywall ONCE (`OnboardingPaywall`), then AI Create. The paywall never opens by
    /// itself after that.
    @State private var isOnboarding = Onboarding.isNeeded()
    /// The paywall over everything (DEBUG `-screen paywall`); otherwise screens open their own.
    @State private var purchaseRoute: PurchaseRoute? = RootView.initialPurchaseRoute
    @Environment(\.scenePhase) private var scenePhase
    /// Ready results not opened yet (the Creations badge).
    @Query(filter: #Predicate<Creation> { $0.statusRaw == "ready" && !$0.seen }) private var unseen: [Creation]
    #if DEBUG
    @State private var isShowingDesignSystem = DebugLaunch.screen == .designSystem
    @State private var isShowingFilterLab = DebugLaunch.screen == .filterLab
    @State private var isShowingKeepCredits = DebugLaunch.flag("keepCreditsSheet")
    #endif

    /// Live backend (staging / prod from the build config) unless the mock is asked for or the build has no config:
    /// mock = the local ledger, `MockGenerationService` and `MockStoreClient` (UI tests, previews, screenshots).
    init(container: ModelContainer) {
        let live = DebugLaunch.usesMockBackend ? nil : BackendSession.live(credits: CreditStore(defaults: Self.serverLedger))
        let credits: CreditStore, purchases: RevenueCatPurchases, service: GenerationService, session: BackendSession
        if let live, let backend = live.backend {
            credits = live.creditStore
            purchases = RevenueCatPurchases(client: RevenueCatStoreClient(), credits: credits)
            purchases.reloadAccount = { [weak live] in await live?.refreshCredits() }
            service = LiveGenerationService(backend: backend)
            session = live
            session.onUserId = { [weak purchases] id in await purchases?.identify(userId: id) }
        } else {
            credits = CreditStore()
            purchases = RevenueCatPurchases(client: MockStoreClient(behaviour: DebugLaunch.purchaseBehaviour).applying(to: credits),
                                            credits: credits, defaults: DebugLaunch.screen == nil ? .standard : nil)
            #if DEBUG
            Self.applyDebugLedger(credits)
            #endif
            // Seeded in-progress creations stay in progress (screenshots, UI tests).
            // `-mockDuration <s>` sets how long mock jobs run (relaunch tests).
            let running: TimeInterval = DebugLaunch.value(for: "mockDuration").flatMap(Double.init)
                ?? (DebugLaunch.flag("seedCreations") ? 3600 : 6)
            service = MockGenerationService(runningDuration: running, failure: DebugLaunch.mockFail,
                                            failNextJob: DebugLaunch.flag("failNextJob"),
                                            echoInput: DebugLaunch.flag("mockEchoPhoto"))
            session = BackendSession(mockWith: credits, signedIn: DebugLaunch.flag("signedIn"))
        }
        let jobs = JobStore(container: container, credits: credits, service: service)
        session.jobs = jobs
        purchases.isGuestAccount = { [weak session] in session?.account.isSignedIn == false }
        let consent = AIConsent()
        #if DEBUG
        Self.applyDebugConsent(consent)
        #endif
        consent.backend = session.backend
        session.consent = consent
        jobs.onConsentRequired = { [weak consent] in await consent?.push() ?? false }
        if let api = session.backend {
            jobs.onDownloadFailed = { reason in
                let report = reason.report
                Task { try? await api.reportDownloadFailed(status: report.status, error: report.error) }
            }
        }
        if session.isLive {
            jobs.onJobFinished = { [weak session] in Task { await session?.refreshCredits() } }
        }
        _credits = State(initialValue: credits)
        _jobs = State(initialValue: jobs)
        _backend = State(initialValue: session)
        _consent = State(initialValue: consent)
        _revenueCat = State(initialValue: purchases)
    }

    /// The last server balance, shown until `/v1/me` answers (kept apart from the mock ledger's keys).
    private static let serverLedger = UserDefaults(suiteName: "com.syarix.lumo.serverCredits")

    var body: some View {
        Group {
            if isOnboarding {
                OnboardingView { choice in
                    HomeGenderPreference().save(choice)
                    aiCreateModel.selectedGender = choice
                    Onboarding.markDone()
                    if OnboardingPaywall.shouldShow() {
                        OnboardingPaywall.markShown()   // before it opens: a kill mid-paywall doesn't bring it back
                        purchaseRoute = .paywall
                    }
                    withAnimation(.easeInOut(duration: 0.3)) { isOnboarding = false }
                }
                .transition(.opacity)
            } else {
                tabs
            }
        }
        .purchaseFlow($purchaseRoute)
        #if DEBUG
        .sheet(isPresented: $isShowingKeepCredits) {
            KeepCreditsSheet { _ in isShowingKeepCredits = false }
        }
        #endif
        .sessionExpiredPrompt()   // reads BackendSession from the environment injected just below
        .environment(router)
        .environment(credits)
        .environment(jobs)
        .environment(backend)
        .environment(consent)
        .environment(revenueCat)
        .sheet(item: $consent.request) { _ in
            AIConsentSheet(onAgree: { consent.agree() }, onNotNow: { consent.notNow() })
        }
        .task {
            await backend.connect()
            await LookAvailability.shared.refresh(from: backend.backend)
            #if DEBUG
            // `-simulateSessionExpired`: Supabase reports the refresh token invalid (mock world; UI tests).
            if DebugLaunch.flag("simulateSessionExpired") { await backend.handleSessionInvalid() }
            #endif
            if !backend.isLive { await revenueCat.startWithoutIdentity() }   // live: after auth (onUserId)
        }
        .lumoToast(cantVerifyToast, duration: 6)
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            credits.refillIfNeeded()
            jobs.resumePending()
            Task { await jobs.recoverUndelivered() }
            Task {
                await backend.connect()
                await LookAvailability.shared.refresh(from: backend.backend)
                await revenueCat.foregroundRefresh()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in
            credits.refillIfNeeded()   // local midnight
        }
    }

    /// "Can't verify your account. Try again." (our API refused the token after one refresh; the session stays).
    private var cantVerifyToast: Binding<ToastMessage?> {
        Binding(get: {
            backend.authNotice == .cantVerify ? .cantVerify { Task { await backend.retryAfterCantVerify() } } : nil
        }, set: { value in
            if value == nil, backend.authNotice == .cantVerify { backend.authNotice = nil }
        })
    }

    private static var initialPurchaseRoute: PurchaseRoute? {
        switch DebugLaunch.screen {
        case .paywall: .paywall
        default: nil
        }
    }

    #if DEBUG
    /// `-plan`, `-planEnds` (auto-renew off), `-credits daily=…,purchased=…`, `-starterBought` (any `-screen` launch
    /// starts from a known ledger: no plan and 12 purchased credits unless given).
    private static func applyDebugLedger(_ credits: CreditStore) {
        guard DebugLaunch.setsLedger else { return }
        let plan = DebugLaunch.plan.map { tier in
            ActivePlan(tier: tier, renewsAt: Calendar.current.date(byAdding: .day, value: 6, to: Calendar.current.startOfDay(for: .now)) ?? .now)
        }
        let starter = DebugLaunch.flag("starterBought")
        let given = DebugLaunch.credits
        credits.debugSet(plan: plan, daily: given?.daily, purchased: given?.purchased ?? (plan == nil ? 12 : 0),
                         starterBought: starter, willRenew: !DebugLaunch.flag("planEnds"))
    }

    /// Any `-screen` launch starts with the AI consent given (UI tests, screenshots) unless `-resetConsent`, or
    /// `-keepConsent` (use what's stored, like a normal launch); `-consentSheet` opens the consent sheet right away.
    private static func applyDebugConsent(_ consent: AIConsent) {
        if DebugLaunch.flag("resetConsent") {
            consent.withdraw()
        } else if DebugLaunch.screen != nil, !consent.isGiven, !DebugLaunch.flag("keepConsent") {
            consent.agree()
        }
        if DebugLaunch.flag("consentSheet") {
            if consent.isGiven { consent.withdraw() }
            consent.request = AIConsent.Request(action: {})
        }
    }
    #endif

    private var tabs: some View {
        ZStack(alignment: .bottom) {
            LumoColor.background.ignoresSafeArea()

            screen
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            Group {
                bottomFade

                FloatingTabBar(
                    selection: $router.selection,
                    badges: [.creations: unseen.count],
                    onLongPress: longPressHandler
                )
                    .padding(.bottom, 8)
            }
            .offset(y: isTabBarHidden ? 140 : 0)
            .opacity(isTabBarHidden ? 0 : 1)
            .allowsHitTesting(!isTabBarHidden)
            .animation(.spring(response: 0.35, dampingFraction: 0.9), value: isTabBarHidden)
        }
        .task {
            #if DEBUG
            DebugSeed.apply(router: router, jobs: jobs, gender: aiCreateModel.lookGender)
            #endif
            jobs.resumeAfterLaunch()
        }
        #if DEBUG
        .fullScreenCover(isPresented: $isShowingDesignSystem) {
            DesignSystemPreview()
        }
        .fullScreenCover(isPresented: $isShowingFilterLab) {
            FilterLabView()
        }
        #endif
    }

    @ViewBuilder
    private var screen: some View {
        @Bindable var router = router
        switch router.selection {
        case .aiCreate: AICreateView(model: aiCreateModel, path: $router.homePath)
        case .filters: FiltersView(path: $router.filtersPath)
        case .creations: CreationsView(path: $router.creationsPath)
        }
    }

    /// The tab bar hides on every pushed screen (look detail, confirm, generating, result, editor).
    private var isTabBarHidden: Bool {
        router.isShowingPushedScreen
    }

    /// Transparent → background 94%, under the tab bar.
    private var bottomFade: some View {
        LinearGradient(
            colors: [LumoColor.background.opacity(0), LumoColor.background.opacity(0.94)],
            startPoint: .top,
            endPoint: .bottom
        )
        .frame(height: 140)
        .frame(maxWidth: .infinity)
        .ignoresSafeArea(edges: .bottom)
        .allowsHitTesting(false)
    }

    /// Long-pressing the AI Create tab opens the design-system screen (DEBUG builds only).
    private var longPressHandler: ((LumoTab) -> Void)? {
        #if DEBUG
        return { tab in
            if tab == .aiCreate { isShowingDesignSystem = true }
        }
        #else
        return nil
        #endif
    }
}

#if DEBUG
#Preview { RootView(container: CreationStore.makeContainer(inMemory: true)) }
#endif

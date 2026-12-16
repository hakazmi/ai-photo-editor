import SwiftData
import SwiftUI

/// App shell: the selected tab's screen full-screen, with the floating tab bar on top.
struct RootView: View {
    @State private var aiCreateModel: AICreateModel = {
        let model = AICreateModel(looks: CatalogStore.shared.looks)
        model.selectedType = DebugLaunch.initialLookType
        model.selectedGender = DebugLaunch.initialGender
        return model
    }()
    @State private var router = AppRouter(selection: DebugLaunch.initialTab, homePath: DebugLaunch.initialHomePath)
    @State private var credits: CreditStore
    @State private var purchases: PurchaseStore
    @State private var jobs: JobStore
    @State private var backend: BackendSession
    /// First launch: onboarding, then the paywall, then AI Create.
    @State private var isOnboarding = Onboarding.isNeeded()
    /// Paywall / packs shown over everything (onboarding, DEBUG `-screen paywall|starter|packs`).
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
    /// mock = the local ledger, `MockGenerationService` and `MockPurchaseService` (UI tests, previews, screenshots).
    init(container: ModelContainer) {
        let live = DebugLaunch.usesMockBackend ? nil : BackendSession.live(credits: CreditStore(defaults: Self.serverLedger))
        let credits: CreditStore, purchases: PurchaseStore, service: GenerationService, session: BackendSession
        if let live, let backend = live.backend {
            credits = live.creditStore
            purchases = PurchaseStore(service: BackendPurchaseService(backend: backend), credits: credits)
            purchases.reconcile = { [weak live] in await live?.refreshCredits() }
            service = LiveGenerationService(backend: backend)
            session = live
        } else {
            credits = CreditStore()
            purchases = PurchaseStore(service: MockPurchaseService(behaviour: DebugLaunch.purchaseBehaviour), credits: credits)
            #if DEBUG
            Self.applyDebugLedger(credits, purchases)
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
        if session.isLive {
            jobs.onJobFinished = { [weak session] in Task { await session?.refreshCredits() } }
        }
        _credits = State(initialValue: credits)
        _purchases = State(initialValue: purchases)
        _jobs = State(initialValue: jobs)
        _backend = State(initialValue: session)
    }

    /// The last server balance, shown until `/v1/me` answers (kept apart from the mock ledger's keys).
    private static let serverLedger = UserDefaults(suiteName: "com.syarix.lumo.serverCredits")

    var body: some View {
        Group {
            if isOnboarding {
                OnboardingView {
                    Onboarding.markDone()
                    purchaseRoute = .paywall
                }
                .transition(.opacity)
            } else {
                tabs
            }
        }
        .purchaseFlow($purchaseRoute) { _ in
            withAnimation(.easeInOut(duration: 0.3)) { isOnboarding = false }
        }
        #if DEBUG
        .sheet(isPresented: $isShowingKeepCredits) {
            KeepCreditsSheet { _ in isShowingKeepCredits = false }
        }
        #endif
        .environment(router)
        .environment(credits)
        .environment(purchases)
        .environment(jobs)
        .environment(backend)
        .task {
            await backend.connect()
            await purchases.refresh()
        }
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            credits.refillIfNeeded()
            jobs.resumePending()
            Task {
                await backend.connect()
                await purchases.refresh()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: RunLoop.main)) { _ in
            credits.refillIfNeeded()   // local midnight
        }
    }

    private static var initialPurchaseRoute: PurchaseRoute? {
        switch DebugLaunch.screen {
        case .paywall: .paywall
        case .starter: .starter
        case .packs: .packs
        default: nil
        }
    }

    #if DEBUG
    /// `-plan`, `-credits daily=…,purchased=…`, `-starterBought` (any `-screen` launch starts from a known ledger:
    /// no plan and 12 purchased credits unless given; the Starter offer not yet shown).
    private static func applyDebugLedger(_ credits: CreditStore, _ purchases: PurchaseStore) {
        guard DebugLaunch.setsLedger else { return }
        let plan = DebugLaunch.plan.map { tier in
            ActivePlan(tier: tier, renewsAt: Calendar.current.date(byAdding: .day, value: 6, to: Calendar.current.startOfDay(for: .now)) ?? .now)
        }
        let starter = DebugLaunch.flag("starterBought")
        let given = DebugLaunch.credits
        credits.debugSet(plan: plan, daily: given?.daily, purchased: given?.purchased ?? (plan == nil ? 12 : 0), starterBought: starter)
        MockPurchaseService.setAccount(plan: plan, starterBought: starter)
        purchases.debugResetStarterOffer()
        // Creations backup banner: visible unless `-backupBannerDismissed`.
        if DebugLaunch.flag("backupBannerDismissed") {
            BackupBanner.dismiss()
        } else {
            UserDefaults.standard.removeObject(forKey: BackupBanner.dismissedKey)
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

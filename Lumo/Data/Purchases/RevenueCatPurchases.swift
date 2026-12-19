import Foundation
import Observation

/// Purchases (payments: STAGING green signal 2026-12-19). The paywall buys through this; credits and the plan come
/// ONLY from our server (`GET /v1/me`, filled by the RevenueCat webhook) into the `CreditStore`: nothing is granted
/// on the phone in the live app.
/// - The store is a `StoreClient`: RevenueCat (live) or `MockStoreClient` (mock world).
/// - RevenueCat's app user id = the LOWERCASED Supabase user id (guests included); a new id → `logIn`, never `logOut`.
/// - After a purchase: `/v1/me` every 1.5 s for up to 20 s until the plan or credits change ("Updating your
///   credits…"); still unchanged → "Purchase complete…" and another refresh on the next foreground.
@MainActor
@Observable
final class RevenueCatPurchases {
    enum Status: Equatable {
        case updating
        case info(String)
        case error(String)
    }

    /// What a purchase came to.
    enum Outcome: Equatable {
        case cancelled, failed
        /// Bought and the server already shows it.
        case completed
        /// Bought, the server doesn't show it yet.
        case pending
    }

    private(set) var items: [StoreItem] = []
    private(set) var isPurchasing = false
    private(set) var isRestoring = false
    var status: Status?
    /// A guest's first purchase went through: "Protect your credits" shows once the paywall closes.
    var signInPromptPending = false

    @ObservationIgnored let client: StoreClient
    @ObservationIgnored let credits: CreditStore
    /// Live: `/v1/me` → `credits.apply`. Mock: nothing (the mock store changed the ledger already).
    @ObservationIgnored var reloadAccount: @MainActor () async -> Void = {}
    @ObservationIgnored var isGuestAccount: @MainActor () -> Bool = { false }
    @ObservationIgnored var pollInterval: Duration = .milliseconds(1500)
    @ObservationIgnored var pollTimeout: Duration = .seconds(20)
    @ObservationIgnored private var appUserId: String?
    @ObservationIgnored private var isReady = false
    @ObservationIgnored private var refreshOnForeground = false
    @ObservationIgnored private var signInPromptShown = false
    @ObservationIgnored private let defaults: UserDefaults?
    static let signInPromptShownKey = "purchases.signInPromptShown"

    init(client: StoreClient, credits: CreditStore, defaults: UserDefaults? = .standard) {
        self.client = client
        self.credits = credits
        self.defaults = defaults
    }

    /// The paywall's state for the current account.
    var paywall: PaywallState {
        PaywallState(tier: credits.plan?.tier, renewsAt: credits.plan?.renewsAt, willRenew: credits.planWillRenew,
                     starterAvailable: !credits.starterBought, items: items)
    }

    var isTestStore: Bool { client.isTestStore }

    // MARK: Identity and loading

    /// The Supabase user id is known (launch) or changed (merge, new guest).
    func identify(userId: String) async {
        let id = userId.lowercased()
        guard !id.isEmpty, id != appUserId else { return }
        appUserId = id
        isReady = await client.identify(id)
        if isReady { await loadItems() }
    }

    /// Mock world: no user id to wait for.
    func startWithoutIdentity() async {
        isReady = await client.identify("mock")
        await loadItems()
    }

    func loadItems() async {
        guard isReady, let loaded = try? await client.items(), !loaded.isEmpty else { return }
        items = loaded
    }

    /// Launch / foreground: packages (if still missing) and, after an unconfirmed purchase, the account again.
    func foregroundRefresh() async {
        if items.isEmpty { await loadItems() }
        guard refreshOnForeground else { return }
        refreshOnForeground = false
        await reloadAccount()
    }

    // MARK: Buying

    func purchase(_ package: StorePackage) async -> Outcome {
        guard !isPurchasing else { return .failed }
        isPurchasing = true
        defer { isPurchasing = false }
        status = nil
        let before = Snapshot(credits)
        do {
            guard try await client.purchase(package) else { return .cancelled }   // cancelled: quiet
        } catch {
            status = .error("Couldn't complete the purchase. Please try again.")
            return .failed
        }
        if isGuestAccount(), !signInPromptShown, !(defaults?.bool(forKey: Self.signInPromptShownKey) ?? false) {
            signInPromptPending = true
        }
        status = .updating
        if await waitForChange(from: before) {
            status = nil
            return .completed
        }
        refreshOnForeground = true
        status = .info("Purchase complete. Your credits will appear in a moment.")
        return .pending
    }

    func restore() async {
        guard !isRestoring else { return }
        isRestoring = true
        defer { isRestoring = false }
        status = nil
        do {
            let any = try await client.restore()
            await reloadAccount()
            status = .info(any ? "Purchases restored" : "No purchases to restore")
        } catch {
            status = .error("Couldn't restore purchases. Please try again.")
        }
    }

    func manageSubscriptions() async { await client.manageSubscriptions() }

    /// The "Protect your credits" prompt showed: never again.
    func markSignInPromptShown() {
        signInPromptPending = false
        signInPromptShown = true
        defaults?.set(true, forKey: Self.signInPromptShownKey)
    }

    private func waitForChange(from before: Snapshot) async -> Bool {
        if Snapshot(credits) != before { return true }
        let clock = ContinuousClock()
        let deadline = clock.now + pollTimeout
        while clock.now < deadline {
            try? await Task.sleep(for: pollInterval)
            await reloadAccount()
            if Snapshot(credits) != before { return true }
        }
        return false
    }

    /// What a purchase changes on the account.
    private struct Snapshot: Equatable {
        var tier: PlanTier?, renewsAt: Date?, daily: Int, purchased: Int, starterBought: Bool
        @MainActor init(_ c: CreditStore) {
            tier = c.plan?.tier; renewsAt = c.plan?.renewsAt; daily = c.daily; purchased = c.purchased
            starterBought = c.starterBought
        }
    }

    #if DEBUG
    /// DEBUG `-paywallUpdating`: shows the "Updating your credits…" state (screenshots).
    func debugShowUpdating() { status = .updating; isPurchasing = true }
    #endif
}

extension MockStoreClient {
    /// The mock "server": a purchase changes the local ledger like the webhook would on the server.
    func applying(to credits: CreditStore) -> MockStoreClient {
        apply = { [weak credits] package in
            guard let credits else { return }
            if let tier = package.plan {
                credits.setPlan(ActivePlan(tier: tier, renewsAt: Date().addingTimeInterval(7 * 86_400)))
            } else {
                credits.addPurchased(package.credits)
                if package == .starter { credits.markStarterBought() }
            }
        }
        return self
    }
}

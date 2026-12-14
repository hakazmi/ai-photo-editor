import Foundation

/// The store. `MockPurchaseService` stands in until StoreKit / RevenueCat (backend phase); only this protocol is
/// used by the app, so the real one swaps in without touching screens.
protocol PurchaseService: Sendable {
    func products() async throws -> [PurchaseProduct]
    /// Buys `productId`. Throws on failure; `.cancelled` when the user closes the sheet.
    func purchase(_ productId: String) async throws -> PurchaseOutcome
    /// Plans and non-consumables on the account (Restore purchases).
    func restore() async throws -> RestoredPurchases
    /// The active subscription, if any.
    var currentPlan: ActivePlan? { get async }
}

/// Fake store: a short delay, then success (or `-purchaseFails` / `-purchaseCancels` in DEBUG builds).
/// What was bought lives in its own UserDefaults keys — the "Apple ID" side, which Delete my data never touches.
actor MockPurchaseService: PurchaseService {
    enum Behaviour: Sendable { case succeed, fail, cancel }

    static let planKey = "mockStore.plan"
    static let starterKey = "mockStore.starterBought"
    static let catalog: [PurchaseProduct] = [
        PurchaseProduct(id: ProductID.plusWeekly, kind: .plan(.plus), price: 6.99, displayPrice: "$6.99",
                        introPrice: 4.99, introDisplayPrice: "$4.99"),
        PurchaseProduct(id: ProductID.goldWeekly, kind: .plan(.gold), price: 9.99, displayPrice: "$9.99",
                        introPrice: 6.99, introDisplayPrice: "$6.99", tag: "BEST VALUE"),
        PurchaseProduct(id: ProductID.starter, kind: .credits(5, offeredOnce: true), price: 0.99, displayPrice: "$0.99"),
        PurchaseProduct(id: ProductID.pack20, kind: .credits(20, offeredOnce: false), price: 3.99, displayPrice: "$3.99"),
        PurchaseProduct(id: ProductID.pack60, kind: .credits(60, offeredOnce: false), price: 9.99, displayPrice: "$9.99",
                        tag: "Most popular"),
        PurchaseProduct(id: ProductID.pack150, kind: .credits(150, offeredOnce: false), price: 19.99, displayPrice: "$19.99"),
    ]

    private nonisolated(unsafe) let defaults: UserDefaults
    private let delay: Duration
    private let behaviour: Behaviour
    private let now: @Sendable () -> Date

    init(defaults: UserDefaults = .standard, delay: Duration = .milliseconds(700), behaviour: Behaviour = .succeed,
         now: @escaping @Sendable () -> Date = Date.init) {
        self.defaults = defaults
        self.delay = delay
        self.behaviour = behaviour
        self.now = now
    }

    func products() async throws -> [PurchaseProduct] { Self.catalog }

    func purchase(_ productId: String) async throws -> PurchaseOutcome {
        guard let product = Self.catalog.first(where: { $0.id == productId }) else { throw PurchaseError.unknownProduct }
        try? await Task.sleep(for: delay)
        switch behaviour {
        case .cancel: return .cancelled
        case .fail: throw PurchaseError.failed
        case .succeed: break
        }
        switch product.kind {
        case .plan(let tier):
            store(ActivePlan(tier: tier, renewsAt: now().addingTimeInterval(7 * 86_400)))
        case .credits(_, let offeredOnce):
            if offeredOnce {
                guard !defaults.bool(forKey: Self.starterKey) else { throw PurchaseError.alreadyOwned }
                defaults.set(true, forKey: Self.starterKey)
            }
        }
        return .purchased
    }

    func restore() async throws -> RestoredPurchases {
        try? await Task.sleep(for: delay)
        if behaviour == .fail { throw PurchaseError.failed }
        return RestoredPurchases(plan: await currentPlan, starterBought: defaults.bool(forKey: Self.starterKey))
    }

    /// The stored plan; a passed renewal date rolls forward a week at a time (the mock always renews).
    var currentPlan: ActivePlan? {
        get async {
            guard let data = defaults.data(forKey: Self.planKey),
                  var plan = try? JSONDecoder().decode(ActivePlan.self, from: data) else { return nil }
            while plan.renewsAt <= now() { plan.renewsAt += 7 * 86_400 }
            return plan
        }
    }

    private func store(_ plan: ActivePlan?) {
        defaults.set(plan.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.planKey)
    }

    /// Sets the account's state directly (DEBUG `-plan`, `-starterBought`; tests).
    nonisolated static func setAccount(plan: ActivePlan?, starterBought: Bool, defaults: UserDefaults = .standard) {
        defaults.set(plan.flatMap { try? JSONEncoder().encode($0) }, forKey: planKey)
        defaults.set(starterBought, forKey: starterKey)
    }
}

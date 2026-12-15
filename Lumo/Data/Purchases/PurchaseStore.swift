import Foundation
import Observation

/// Screens buy and restore through this: it talks to the `PurchaseService` and applies the result to the
/// `CreditStore` (plan → daily allowance, packs → purchased credits, starter → offered once).
@MainActor
@Observable
final class PurchaseStore {
    private(set) var products: [PurchaseProduct] = MockPurchaseService.catalog
    /// The paywall's Starter pack offer has been shown (it shows on the first close only).
    private(set) var starterOfferShown: Bool

    @ObservationIgnored let service: PurchaseService
    @ObservationIgnored let credits: CreditStore
    @ObservationIgnored private let defaults: UserDefaults?
    /// Live backend: reloads the balance from the server (`/v1/me`) after every purchase and on refresh.
    @ObservationIgnored var reconcile: (@MainActor () async -> Void)?
    static let starterOfferKey = "paywall.starterOfferShown"

    init(service: PurchaseService, credits: CreditStore, defaults: UserDefaults? = .standard) {
        self.service = service
        self.credits = credits
        self.defaults = defaults
        starterOfferShown = defaults?.bool(forKey: Self.starterOfferKey) ?? false
    }

    /// Loads products and syncs the plan with the store (launch, foreground).
    func refresh() async {
        if let loaded = try? await service.products(), !loaded.isEmpty { products = loaded }
        if let reconcile {
            await reconcile()
        } else {
            credits.setPlan(await service.currentPlan)
            credits.refillIfNeeded()
        }
    }

    func product(_ id: String) -> PurchaseProduct? { products.first { $0.id == id } }
    func plan(_ tier: PlanTier) -> PurchaseProduct? { product(tier.productId) }
    var creditPacks: [PurchaseProduct] { ProductID.creditPacks.compactMap(product) }
    var starter: PurchaseProduct? { credits.starterBought ? nil : product(ProductID.starter) }

    /// Closing the paywall the first time offers the Starter pack, unless it was bought.
    var shouldOfferStarter: Bool { !starterOfferShown && !credits.starterBought }

    func markStarterOffered() {
        starterOfferShown = true
        defaults?.set(true, forKey: Self.starterOfferKey)
    }

    /// Buys `productId` and applies it. Returns false when the user cancelled; throws on failure.
    @discardableResult
    func buy(_ productId: String) async throws -> Bool {
        guard let product = product(productId) else { throw PurchaseError.unknownProduct }
        guard try await service.purchase(productId) == .purchased else { return false }
        switch product.kind {
        case .plan:
            credits.setPlan(await service.currentPlan)
        case .credits(let count, let offeredOnce):
            credits.addPurchased(count)
            if offeredOnce { credits.markStarterBought() }
        }
        await reconcile?()
        return true
    }

    /// Restores plans and the starter pack. Returns false when there was nothing to restore.
    func restore() async throws -> Bool {
        let restored = try await service.restore()
        if let plan = restored.plan { credits.setPlan(plan) }
        if restored.starterBought { credits.markStarterBought() }
        await reconcile?()
        return !restored.isEmpty
    }

    #if DEBUG
    func debugResetStarterOffer(shown: Bool = false) {
        starterOfferShown = shown
        defaults?.set(shown, forKey: Self.starterOfferKey)
    }
    #endif
}

/// Sign in (later: Apple / Google through the backend). The mock always answers "not yet".
protocol AuthService: Sendable {
    func signIn(with provider: AuthProvider) async throws
}

enum AuthProvider: String, Sendable { case apple, google }

enum AuthError: LocalizedError {
    case notAvailableYet

    var errorDescription: String? { "Sign-in arrives in the next update" }
}

struct MockAuthService: AuthService {
    func signIn(with provider: AuthProvider) async throws {
        throw AuthError.notAvailableYet
    }
}

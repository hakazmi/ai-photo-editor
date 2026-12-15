import Foundation

/// Purchases through the backend's dev endpoints until real payments (RevenueCat replaces this behind the same
/// protocol): credit packs and the Starter pack add to the purchased balance (`POST /v1/dev/credits`; the Starter
/// pack also marks `starter_pack_used`), Plus / Gold set the tier for 7 days (`POST /v1/dev/tier`).
struct BackendPurchaseService: PurchaseService {
    let backend: BackendService

    func products() async throws -> [PurchaseProduct] { MockPurchaseService.catalog }

    func purchase(_ productId: String) async throws -> PurchaseOutcome {
        guard let product = MockPurchaseService.catalog.first(where: { $0.id == productId }) else {
            throw PurchaseError.unknownProduct
        }
        do {
            switch product.kind {
            case .plan(let tier):
                _ = try await backend.devSetTier(tier.rawValue, days: 7)
            case .credits(let count, let offeredOnce):
                let me = try await backend.me()
                if offeredOnce, !me.starterPackEligible { throw PurchaseError.alreadyOwned }
                _ = try await backend.devSetCredits(purchased: me.purchasedCredits + count, daily: nil,
                                                    starterPackUsed: offeredOnce ? true : nil)
            }
        } catch let error as PurchaseError {
            throw error
        } catch {
            throw PurchaseError.failed
        }
        return .purchased
    }

    func restore() async throws -> RestoredPurchases {
        guard let me = try? await backend.me() else { throw PurchaseError.failed }
        return RestoredPurchases(plan: me.plan, starterBought: !me.starterPackEligible)
    }

    var currentPlan: ActivePlan? {
        get async { try? await backend.me().plan }
    }
}

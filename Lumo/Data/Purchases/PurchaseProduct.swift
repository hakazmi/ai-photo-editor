import Foundation

/// Product ids (the App Store Connect ids later).
enum ProductID {
    static let plusWeekly = "plus_weekly"
    static let goldWeekly = "gold_weekly"
    static let starter = "starter_5"
    static let pack20 = "pack_20"
    static let pack60 = "pack_60"
    static let pack150 = "pack_150"

    static let creditPacks = [pack20, pack60, pack150]
}

/// The subscription plans: credits refilled every day.
enum PlanTier: String, Codable, CaseIterable, Sendable {
    case plus, gold

    var name: String {
        switch self {
        case .plus: "Plus"
        case .gold: "Gold"
        }
    }

    var dailyCredits: Int {
        switch self {
        case .plus: 5
        case .gold: 10
        }
    }

    var productId: String {
        switch self {
        case .plus: ProductID.plusWeekly
        case .gold: ProductID.goldWeekly
        }
    }
}

/// An active subscription.
struct ActivePlan: Codable, Equatable, Sendable {
    var tier: PlanTier
    var renewsAt: Date
}

/// A product as the store describes it. Views show `displayPrice` / `introDisplayPrice` (localised by the store),
/// never a hard-coded price.
struct PurchaseProduct: Identifiable, Hashable, Sendable {
    enum Kind: Hashable, Sendable {
        /// Weekly plan with an intro price for the first week.
        case plan(PlanTier)
        /// One-time credits (`offeredOnce`: the starter pack, hidden after purchase).
        case credits(Int, offeredOnce: Bool)
    }

    let id: String
    let kind: Kind
    let price: Decimal
    let displayPrice: String
    var introPrice: Decimal? = nil
    var introDisplayPrice: String? = nil
    /// Small label on the row ("Most popular").
    var tag: String? = nil
    var currencyCode = "USD"
    /// The storefront's locale: prices are formatted like the store formats `displayPrice`.
    var priceLocale = Locale(identifier: "en_US")

    var plan: PlanTier? {
        if case .plan(let tier) = kind { return tier }
        return nil
    }

    /// Credits per purchase (packs) or per day (plans).
    var credits: Int {
        switch kind {
        case .plan(let tier): tier.dailyCredits
        case .credits(let count, _): count
        }
    }

    /// "$0.17 per credit" (packs).
    var pricePerCredit: String {
        let each = credits > 0 ? price / Decimal(credits) : price
        let rounded = each.formatted(.currency(code: currencyCode).locale(priceLocale).precision(.fractionLength(2)))
        return "\(rounded) per credit"
    }
}

enum PurchaseOutcome: Equatable, Sendable {
    case purchased
    /// The user closed the system sheet: nothing happens.
    case cancelled
}

enum PurchaseError: LocalizedError, Equatable {
    case failed
    case unknownProduct
    case alreadyOwned

    var errorDescription: String? {
        switch self {
        case .failed: "Purchase didn't go through. Please try again."
        case .unknownProduct: "This item isn't available right now."
        case .alreadyOwned: "You already have this."
        }
    }
}

/// What `restore()` found on the account (one-time credits are consumed and never restored).
struct RestoredPurchases: Equatable, Sendable {
    var plan: ActivePlan?
    var starterBought: Bool

    var isEmpty: Bool { plan == nil && !starterBought }
}

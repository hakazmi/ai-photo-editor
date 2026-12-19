import Foundation

/// The four RevenueCat packages in the "default" offering (package identifiers). Product ids live in RevenueCat /
/// App Store Connect (lumo_gold_weekly, lumo_plus_weekly, lumo_starter_5, lumo_pack_40).
enum StorePackage: String, CaseIterable, Sendable {
    case gold = "gold_weekly"
    case plus = "plus_weekly"
    case starter
    case pack40 = "pack_40"

    var plan: PlanTier? {
        switch self {
        case .gold: .gold
        case .plus: .plus
        case .starter, .pack40: nil
        }
    }

    /// Credits per purchase (packs) or per day (plans).
    var credits: Int {
        switch self {
        case .gold: PlanTier.gold.dailyCredits
        case .plus: PlanTier.plus.dailyCredits
        case .starter: 5
        case .pack40: 40
        }
    }

    var title: String {
        switch self {
        case .gold: "Gold"
        case .plus: "Plus"
        case .starter: "Starter Pack"
        case .pack40: "40 Credits"
        }
    }
}

enum PeriodUnit: String, Sendable { case day, week, month, year }

/// A subscription intro offer as the store describes it (prices localized by StoreKit).
struct IntroOffer: Equatable, Sendable {
    var price: String
    var isFree: Bool
    var periodValue: Int
    var periodUnit: PeriodUnit
    /// Pay-as-you-go: how many periods at the intro price (1 otherwise).
    var cycles: Int = 1
}

/// One package as the paywall shows it. `price` is StoreKit's localized priceString, never hard-coded.
struct StoreItem: Identifiable, Equatable, Sendable {
    var package: StorePackage
    var price: String
    var intro: IntroOffer? = nil
    var introEligible = false

    var id: String { package.rawValue }
}

/// Paywall copy (pure; unit-tested).
enum PaywallText {
    static let title = "Unlock more looks"
    static let subtitle = "1 credit = 1 AI look"

    /// "$7.99 for the first week, then $11.99/week" when eligible for an intro offer, else "$11.99/week".
    /// Packs: the price alone.
    static func priceLine(_ item: StoreItem) -> String {
        guard item.package.plan != nil else { return item.price }
        let regular = "\(item.price)/week"
        guard item.introEligible, let intro = item.intro else { return regular }
        return "\(intro.isFree ? "Free" : intro.price) for \(firstPeriod(intro)), then \(regular)"
    }

    /// "the first week", "the first 2 weeks", "the first month".
    static func firstPeriod(_ intro: IntroOffer) -> String {
        let count = max(1, intro.periodValue) * max(1, intro.cycles)
        return count == 1 ? "the first \(intro.periodUnit.rawValue)" : "the first \(count) \(intro.periodUnit.rawValue)s"
    }

    /// The App Review renewal terms under the button (plans only).
    static func renewalTerms(price: String) -> String {
        "Weekly subscription, renews automatically at \(price)/week until cancelled. Cancel anytime in Settings at "
            + "least 24 hours before renewal. Payment is charged to your Apple ID."
    }

    static let packTerms = "One-time purchase. Credits never expire."

    /// "You're on Plus · renews Dec 26" / "You're on Plus · ends Dec 26".
    static func currentPlan(_ tier: PlanTier, until date: Date?, willRenew: Bool, locale: Locale = .current) -> String {
        let base = "You're on \(tier.name)"
        guard let date else { return base }
        let day = date.formatted(.dateTime.month(.abbreviated).day().locale(locale))
        return "\(base) · \(willRenew ? "renews" : "ends") \(day)"
    }

    /// Plans: "10 credits every day"; packs: "5 credits, one-time" / "One-time, never expire".
    static func detail(_ package: StorePackage) -> String {
        switch package {
        case .gold, .plus: "\(package.credits) credits every day"
        case .starter: "5 credits, one-time"
        case .pack40: "One-time, never expire"
        }
    }
}

/// What the paywall shows for an account (pure; unit-tested). Built from the server's plan (`CreditStore`, filled by
/// `/v1/me`) and the store's packages.
struct PaywallState: Equatable {
    var tier: PlanTier?
    var renewsAt: Date?
    var willRenew = true
    var starterAvailable = true
    var items: [StoreItem]

    /// No plan: Gold then Plus. Plus: Gold as an upgrade. Gold: none.
    var plans: [StoreItem] {
        let wanted: [StorePackage] = switch tier {
        case nil: [.gold, .plus]
        case .plus?: [.gold]
        case .gold?: []
        }
        return wanted.compactMap(item)
    }

    /// Starter Pack (only while available), then 40 Credits.
    var packs: [StoreItem] {
        (starterAvailable ? [StorePackage.starter, .pack40] : [.pack40]).compactMap(item)
    }

    var visible: [StorePackage] { (plans + packs).map(\.package) }

    /// Gold when offered (pre-selected), else the first pack.
    var defaultSelection: StorePackage? { visible.first }

    /// The selection if it's still shown (e.g. Starter just bought), else the default.
    func validSelection(_ selected: StorePackage?) -> StorePackage? {
        selected.flatMap { visible.contains($0) ? $0 : nil } ?? defaultSelection
    }

    func isUpgrade(_ package: StorePackage) -> Bool { tier == .plus && package == .gold }

    func buttonTitle(_ package: StorePackage) -> String {
        switch package {
        case .gold: isUpgrade(.gold) ? "Upgrade to Gold" : "Start Gold"
        case .plus: "Start Plus"
        case .starter: "Buy Starter Pack"
        case .pack40: "Buy 40 Credits"
        }
    }

    /// Small print under the button: renewal terms for plans, one-time terms for packs.
    func terms(_ package: StorePackage) -> String {
        guard package.plan != nil, let item = item(package) else { return PaywallText.packTerms }
        return PaywallText.renewalTerms(price: item.price)
    }

    var currentPlanLine: String? {
        tier.map { PaywallText.currentPlan($0, until: renewsAt, willRenew: willRenew) }
    }

    func item(_ package: StorePackage) -> StoreItem? { items.first { $0.package == package } }
}

import Foundation
import Observation

enum CreditError: Error, Equatable {
    case insufficient
}

/// Where spent credits came from, so a refund goes back to the same bucket.
struct CreditSpend: Equatable, Sendable {
    var daily: Int
    var purchased: Int

    var total: Int { daily + purchased }
}

/// The credit ledger, persisted in UserDefaults. With the live backend the server is the only source of truth:
/// `apply(_:)` takes `/v1/me` as it is (spends and refunds only show the change until the next reconcile) and the
/// local midnight refill is off. In the mock world (UI tests, previews, no backend config) it is the whole ledger:
/// - daily credits: the plan's allowance, refilled at local midnight, never rolled over (no plan → none);
/// - purchased credits: never expire;
/// - spending takes daily credits first; refunds go back to the bucket they came from.
@MainActor
@Observable
final class CreditStore {
    private(set) var daily: Int
    private(set) var purchased: Int
    private(set) var plan: ActivePlan?
    /// The one-time starter pack was bought (it isn't offered again).
    private(set) var starterBought: Bool
    /// The plan renews (false: auto-renew is off and it ends at `plan.renewsAt`). From `/v1/me` `will_renew`.
    private(set) var planWillRenew = true
    /// The account has or had a plan (`/v1/me`: plan not none, or `expires_at` set): Account & data then warns that
    /// deleting the account doesn't cancel the App Store subscription.
    private(set) var hasOrHadPlan = false
    /// Balances come from the server (`apply`); no local refill.
    private(set) var isServerBacked = false
    /// The account is a guest (anonymous) one; nil until the server said.
    private(set) var isGuest: Bool?

    /// Start of the day the daily credits were last refilled.
    @ObservationIgnored private var refillDay: Date
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let calendar: Calendar

    private enum Key {
        static let daily = "credits.daily", purchased = "credits.purchased", plan = "credits.plan"
        static let starter = "credits.starterBought", refillDay = "credits.refillDay", hadPlan = "credits.hadPlan"
    }

    /// Loads the ledger from `defaults` (nil: in memory only, starting with `purchased` credits and no plan).
    init(defaults: UserDefaults? = .standard, purchased: Int = 0, now: @escaping () -> Date = Date.init,
         calendar: Calendar = .current) {
        self.defaults = defaults
        self.now = now
        self.calendar = calendar
        let storedDay = defaults?.object(forKey: Key.refillDay) as? Date
        let storedPlan = defaults?.data(forKey: Key.plan).flatMap { try? JSONDecoder().decode(ActivePlan.self, from: $0) }
        plan = storedPlan
        daily = storedDay == nil ? storedPlan?.tier.dailyCredits ?? 0 : defaults?.integer(forKey: Key.daily) ?? 0
        self.purchased = defaults?.object(forKey: Key.purchased) == nil ? max(0, purchased) : defaults?.integer(forKey: Key.purchased) ?? 0
        starterBought = defaults?.bool(forKey: Key.starter) ?? false
        hasOrHadPlan = storedPlan != nil || defaults?.bool(forKey: Key.hadPlan) == true
        refillDay = storedDay ?? calendar.startOfDay(for: now())
        refillIfNeeded()
    }

    var balance: Int { daily + purchased }
    var canAfford: Bool { balance >= 1 }
    var hasPlan: Bool { plan != nil }

    /// On a new local day: daily credits = the plan's allowance (what was left yesterday is gone).
    func refillIfNeeded() {
        guard !isServerBacked else { return }   // the server refills
        let today = calendar.startOfDay(for: now())
        guard today > refillDay else { return }
        refillDay = today
        daily = plan?.tier.dailyCredits ?? 0
        save()
    }

    /// Takes `amount` credits (daily first), or throws `CreditError.insufficient` and changes nothing.
    @discardableResult
    func spend(_ amount: Int = 1) throws -> CreditSpend {
        refillIfNeeded()
        guard amount >= 0, balance >= amount else { throw CreditError.insufficient }
        let fromDaily = min(daily, amount)
        daily -= fromDaily
        purchased -= amount - fromDaily
        save()
        return CreditSpend(daily: fromDaily, purchased: amount - fromDaily)
    }

    func refund(_ spend: CreditSpend) {
        daily += max(0, spend.daily)
        purchased += max(0, spend.purchased)
        save()
    }

    func addPurchased(_ amount: Int) {
        purchased += max(0, amount)
        save()
    }

    /// A plan became active (bought, restored or renewed) or ended (nil). A new or changed plan sets today's daily
    /// credits to its allowance; an ended plan keeps today's credits until midnight.
    func setPlan(_ newPlan: ActivePlan?) {
        let changedTier = newPlan?.tier != plan?.tier
        plan = newPlan
        if newPlan != nil { hasOrHadPlan = true }
        if let newPlan, changedTier {
            daily = newPlan.tier.dailyCredits
            refillDay = calendar.startOfDay(for: now())
        }
        save()
    }

    /// The server's balance (`GET /v1/me`): launch, foreground, after every job and purchase.
    func apply(_ me: MeResponse) {
        isServerBacked = true
        isGuest = me.isGuest
        daily = max(0, me.dailyCredits)
        purchased = max(0, me.purchasedCredits)
        plan = me.plan
        starterBought = !(me.starterAvailable ?? me.starterPackEligible)
        planWillRenew = me.willRenew ?? true
        hasOrHadPlan = me.plan != nil || me.expiresAt != nil
        refillDay = calendar.startOfDay(for: now())
        save()
    }

    func markStarterBought() {
        starterBought = true
        save()
    }

    #if DEBUG
    /// Sets the whole ledger (DEBUG `-plan`, `-credits`, `-starterBought`): refilled today, so it stays as given.
    func debugSet(plan: ActivePlan?, daily: Int?, purchased: Int, starterBought: Bool, willRenew: Bool = true) {
        self.plan = plan
        planWillRenew = willRenew
        hasOrHadPlan = plan != nil
        self.daily = daily ?? plan?.tier.dailyCredits ?? 0
        self.purchased = purchased
        self.starterBought = starterBought
        refillDay = calendar.startOfDay(for: now())
        save()
    }
    #endif

    private func save() {
        guard let defaults else { return }
        defaults.set(daily, forKey: Key.daily)
        defaults.set(purchased, forKey: Key.purchased)
        defaults.set(plan.flatMap { try? JSONEncoder().encode($0) }, forKey: Key.plan)
        defaults.set(starterBought, forKey: Key.starter)
        defaults.set(hasOrHadPlan, forKey: Key.hadPlan)
        defaults.set(refillDay, forKey: Key.refillDay)
    }
}

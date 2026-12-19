import XCTest
@testable import Lumo

/// The paywall's price / intro text and its state logic (which plans and packs show, selection, button titles,
/// terms, current plan), plus the store model's purchase outcomes with the mock store.
@MainActor
final class PaywallTests: XCTestCase {
    private let gold = StoreItem(package: .gold, price: "$11.99",
                                 intro: IntroOffer(price: "$7.99", isFree: false, periodValue: 1, periodUnit: .week),
                                 introEligible: true)
    private let plus = StoreItem(package: .plus, price: "$7.99")
    private let starter = StoreItem(package: .starter, price: "$1.99")
    private let pack = StoreItem(package: .pack40, price: "$9.99")
    private var all: [StoreItem] { [gold, plus, starter, pack] }

    // MARK: Price text

    func testEligibleIntroShowsIntroThenRegular() {
        XCTAssertEqual(PaywallText.priceLine(gold), "$7.99 for the first week, then $11.99/week")
    }

    func testNotEligibleOrNoIntroShowsRegularOnly() {
        var notEligible = gold
        notEligible.introEligible = false
        XCTAssertEqual(PaywallText.priceLine(notEligible), "$11.99/week")
        XCTAssertEqual(PaywallText.priceLine(plus), "$7.99/week", "no intro offer (Test Store)")
        var eligibleWithoutIntro = plus
        eligibleWithoutIntro.introEligible = true
        XCTAssertEqual(PaywallText.priceLine(eligibleWithoutIntro), "$7.99/week")
    }

    func testIntroPeriodsAndFreeTrials() {
        var item = gold
        item.intro = IntroOffer(price: "$0.00", isFree: true, periodValue: 3, periodUnit: .day)
        XCTAssertEqual(PaywallText.priceLine(item), "Free for the first 3 days, then $11.99/week")
        item.intro = IntroOffer(price: "$5.99", isFree: false, periodValue: 1, periodUnit: .week, cycles: 2)
        XCTAssertEqual(PaywallText.priceLine(item), "$5.99 for the first 2 weeks, then $11.99/week")
        item.intro = IntroOffer(price: "$4.99", isFree: false, periodValue: 1, periodUnit: .month)
        XCTAssertEqual(PaywallText.priceLine(item), "$4.99 for the first month, then $11.99/week")
    }

    func testPacksShowThePriceAlone() {
        XCTAssertEqual(PaywallText.priceLine(pack), "$9.99")
        XCTAssertEqual(PaywallText.detail(.starter), "5 credits, one-time")
        XCTAssertEqual(PaywallText.detail(.gold), "10 credits every day")
        XCTAssertEqual(PaywallText.detail(.plus), "5 credits every day")
    }

    func testPriceLineSplitsForTheCard() {
        let parts = PaywallOptionCard.split("$7.99 for the first week, then $11.99/week")
        XCTAssertEqual(parts.main, "$7.99")
        XCTAssertEqual(parts.rest, "for the first week, then $11.99/week")
        XCTAssertNil(PaywallOptionCard.split("$11.99/week").rest)
    }

    func testRenewalTermsUseTheLocalizedPrice() {
        XCTAssertEqual(PaywallText.renewalTerms(price: "11,99 €"),
                       "Weekly subscription, renews automatically at 11,99 €/week until cancelled. Cancel anytime in "
                       + "Settings at least 24 hours before renewal. Payment is charged to your Apple ID.")
    }

    // MARK: State

    func testNewUserSeesGoldPreselectedThenPlusAndBothPacks() {
        let state = PaywallState(items: all)
        XCTAssertEqual(state.plans.map(\.package), [.gold, .plus])
        XCTAssertEqual(state.packs.map(\.package), [.starter, .pack40])
        XCTAssertEqual(state.defaultSelection, .gold)
        XCTAssertEqual(state.buttonTitle(.gold), "Start Gold")
        XCTAssertEqual(state.buttonTitle(.plus), "Start Plus")
        XCTAssertEqual(state.buttonTitle(.starter), "Buy Starter Pack")
        XCTAssertEqual(state.buttonTitle(.pack40), "Buy 40 Credits")
        XCTAssertNil(state.currentPlanLine)
        XCTAssertTrue(state.terms(.gold).contains("$11.99/week"))
        XCTAssertEqual(state.terms(.pack40), PaywallText.packTerms)
    }

    func testStarterHiddenWhenNotAvailableAndSelectionFallsBack() {
        let state = PaywallState(starterAvailable: false, items: all)
        XCTAssertEqual(state.packs.map(\.package), [.pack40])
        XCTAssertEqual(state.validSelection(.starter), .gold, "a vanished selection falls back to the default")
        XCTAssertEqual(state.validSelection(.pack40), .pack40)
    }

    func testPlusSeesGoldAsUpgrade() {
        let renews = Date(timeIntervalSince1970: 1_800_000_000)
        let state = PaywallState(tier: .plus, renewsAt: renews, willRenew: true, items: all)
        XCTAssertEqual(state.plans.map(\.package), [.gold])
        XCTAssertEqual(state.buttonTitle(.gold), "Upgrade to Gold")
        XCTAssertEqual(state.defaultSelection, .gold)
        XCTAssertEqual(PaywallText.currentPlan(.plus, until: renews, willRenew: true, locale: Locale(identifier: "en_US")),
                       "You're on Plus · renews Jan 15")
        XCTAssertEqual(PaywallText.currentPlan(.plus, until: renews, willRenew: false, locale: Locale(identifier: "en_US")),
                       "You're on Plus · ends Jan 15")
    }

    func testGoldSeesOnlyPacks() {
        let state = PaywallState(tier: .gold, renewsAt: .now, items: all)
        XCTAssertTrue(state.plans.isEmpty)
        XCTAssertEqual(state.visible, [.starter, .pack40])
        XCTAssertEqual(state.defaultSelection, .starter)
        XCTAssertTrue(state.currentPlanLine?.hasPrefix("You're on Gold") ?? false)
    }

    func testMissingPackagesAreSkipped() {
        let state = PaywallState(items: [plus, pack])
        XCTAssertEqual(state.visible, [.plus, .pack40])
        XCTAssertEqual(state.defaultSelection, .plus)
        XCTAssertNil(PaywallState(items: []).defaultSelection)
    }

    // MARK: Store model (mock store)

    func testCancelIsQuietAndFailureShowsOneMessage() async {
        let credits = CreditStore(defaults: nil)
        let client = MockStoreClient(behaviour: .cancel, delay: .zero)
        let store = RevenueCatPurchases(client: client, credits: credits, defaults: nil)
        await store.startWithoutIdentity()
        let cancelled = await store.purchase(.gold)
        XCTAssertEqual(cancelled, .cancelled)
        XCTAssertNil(store.status, "cancel: no message")
        client.behaviour = .fail
        let failed = await store.purchase(.gold)
        XCTAssertEqual(failed, .failed)
        XCTAssertEqual(store.status, .error("Couldn't complete the purchase. Please try again."))
        XCTAssertEqual(credits.balance, 0)
    }

    func testCompletedPurchaseIsSeenOnTheAccount() async {
        let credits = CreditStore(defaults: nil)
        let store = RevenueCatPurchases(client: MockStoreClient(delay: .zero).applying(to: credits), credits: credits,
                                        defaults: nil)
        await store.startWithoutIdentity()
        XCTAssertEqual(store.items.map(\.package), [.gold, .plus, .starter, .pack40])
        let outcome = await store.purchase(.starter)
        XCTAssertEqual(outcome, .completed)
        XCTAssertNil(store.status)
        XCTAssertEqual(credits.purchased, 5)
        XCTAssertFalse(store.paywall.starterAvailable, "Starter hidden after buying")
    }

    func testRestoreMessages() async {
        let credits = CreditStore(defaults: nil)
        let client = MockStoreClient(delay: .zero).applying(to: credits)
        let store = RevenueCatPurchases(client: client, credits: credits, defaults: nil)
        await store.startWithoutIdentity()
        await store.restore()
        XCTAssertEqual(store.status, .info("No purchases to restore"))
        _ = await store.purchase(.plus)
        await store.restore()
        XCTAssertEqual(store.status, .info("Purchases restored"))
    }
}

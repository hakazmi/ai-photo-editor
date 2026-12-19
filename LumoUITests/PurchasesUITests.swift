import XCTest

/// Payments: onboarding (no paywall), buying Gold + Protect your credits, the credit gate (paywall, then straight on),
/// Profile, Delete my data, and the Clear all copy. With `TEST_RUNNER_LUMO_SHOTS_DIR=<abs path>` the purchase toast
/// and the Profile settings are saved as screenshots.
final class PurchasesUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    private func openAccountData(_ app: XCUIApplication) {
        let row = element(app, "profile.accountData")
        for _ in 0..<4 where !row.isHittable { app.swipeUp() }
        row.tap()
        XCTAssertTrue(element(app, "accountData.title").waitForExistence(timeout: 5))
    }

    private func launch(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments + ["-reduceMotion", "YES"]
        app.launch()
        return app
    }

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id]
    }

    private func all(_ app: XCUIApplication, _ id: String) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(identifier: id)
    }

    private func waitFor(_ element: XCUIElement, _ format: String, timeout: TimeInterval = 10) {
        expectation(for: NSPredicate(format: format), evaluatedWith: element)
        waitForExpectations(timeout: timeout)
    }

    private func shot(_ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["LUMO_SHOTS_DIR"], !dir.isEmpty else { return }
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
    }

    private func finishOnboarding(_ app: XCUIApplication) {
        XCTAssertTrue(element(app, "onboarding.continue").waitForExistence(timeout: 10))
        element(app, "onboarding.continue").tap()
        XCTAssertTrue(element(app, "onboarding.gender.title").waitForExistence(timeout: 5))
        element(app, "onboarding.gender.continue").tap()
    }

    func testOnboardingPaywallAppearsOnceAndNotOnTheSecondLaunch() {
        var app = launch(["-resetOnboarding", "-useMockBackend"])
        finishOnboarding(app)
        XCTAssertTrue(element(app, "paywall.title").waitForExistence(timeout: 5), "the first onboarding ends on the paywall")
        XCTAssertTrue(element(app, "paywall.close").isHittable, "close visible at once")
        shot("onboarding-paywall")
        element(app, "paywall.close").tap()
        XCTAssertTrue(element(app, "home.credits").waitForExistence(timeout: 5), "then AI Create")
        app.terminate()
        app = launch(["-useMockBackend"])
        XCTAssertTrue(element(app, "home.credits").waitForExistence(timeout: 10))
        sleep(2)
        XCTAssertFalse(element(app, "onboarding.title").exists)
        XCTAssertFalse(element(app, "paywall.title").exists, "never again on its own")
    }

    func testReinstallShowsOnboardingButNotThePaywallAgain() {
        var app = launch(["-resetOnboarding", "-useMockBackend"])
        finishOnboarding(app)
        XCTAssertTrue(element(app, "paywall.close").waitForExistence(timeout: 5))
        element(app, "paywall.close").tap()
        app.terminate()
        app = launch(["-simulateReinstall", "-useMockBackend"])   // UserDefaults gone, Keychain kept
        finishOnboarding(app)
        XCTAssertTrue(element(app, "home.credits").waitForExistence(timeout: 5))
        sleep(1)
        XCTAssertFalse(element(app, "paywall.title").exists, "the Keychain flag survives a reinstall")
    }

    func testBuyGoldThenProtectCreditsPrompt() {
        let app = launch(["-screen", "paywall", "-credits", "0"])
        XCTAssertTrue(element(app, "paywall.title").waitForExistence(timeout: 10))
        XCTAssertTrue(element(app, "paywall.close").isHittable, "close is always visible")
        XCTAssertEqual(element(app, "paywall.continue").label, "Start Gold", "Gold is pre-selected")
        XCTAssertTrue(element(app, "paywall.finePrint").label.hasPrefix("Weekly subscription, renews automatically at $11.99/week"))
        element(app, "paywall.continue").tap()
        XCTAssertTrue(element(app, "keepCredits.title").waitForExistence(timeout: 8), "a guest's first purchase asks to sign in")
        shot("s8-protect-credits")
        element(app, "keepCredits.notNow").tap()
        let credits = element(app, "home.credits")
        XCTAssertTrue(credits.waitForExistence(timeout: 6))
        waitFor(credits, "label == '10 credits'")
    }

    func testOutOfCreditsWithGoldShowsPacksThenGenerates() {
        let app = launch(["-screen", "confirmPhoto", "-mockPhoto", "-plan", "gold", "-credits", "daily=0,purchased=0",
                          "-signedIn"])
        let create = element(app, "confirm.create")
        XCTAssertTrue(create.waitForExistence(timeout: 10))
        XCTAssertEqual(element(app, "confirm.credits").label, "0 credits")
        create.tap()
        XCTAssertTrue(element(app, "paywall.title").waitForExistence(timeout: 5), "the gate opens the paywall")
        XCTAssertFalse(element(app, "paywall.plan.gold").exists, "Gold users see packs only")
        XCTAssertTrue(element(app, "paywall.pack.pack_40").exists)
        element(app, "paywall.pack.pack_40").tap()
        XCTAssertEqual(element(app, "paywall.continue").label, "Buy 40 Credits")
        element(app, "paywall.continue").tap()
        XCTAssertTrue(element(app, "generating.title").waitForExistence(timeout: 10), "back to the same look, continuing")
    }

    func testNoCreditsOpensPaywallAndSubmitsNothing() {
        let app = launch(["-screen", "confirmPhoto", "-mockPhoto", "-credits", "0"])
        let create = element(app, "confirm.create")
        XCTAssertTrue(create.waitForExistence(timeout: 10))
        create.tap()
        XCTAssertTrue(element(app, "paywall.title").waitForExistence(timeout: 5))
        XCTAssertEqual(element(app, "paywall.continue").label, "Start Gold")
        element(app, "paywall.close").tap()
        XCTAssertTrue(create.waitForExistence(timeout: 5), "closing returns to the same look")
        XCTAssertFalse(element(app, "generating.title").exists, "no job without credits")
    }

    func testPlusSubscriberSeesUpgradeToGold() {
        let app = launch(["-screen", "paywall", "-plan", "plus", "-starterBought"])
        XCTAssertTrue(element(app, "paywall.currentPlan").waitForExistence(timeout: 10))
        XCTAssertTrue(element(app, "paywall.currentPlan").label.hasPrefix("You're on Plus · renews"))
        XCTAssertTrue(element(app, "paywall.manage").exists)
        XCTAssertFalse(element(app, "paywall.plan.plus").exists)
        XCTAssertFalse(element(app, "paywall.pack.starter").exists, "Starter hidden once bought")
        XCTAssertEqual(element(app, "paywall.continue").label, "Upgrade to Gold")
    }

    func testProfileShowsGuestCreditsWithoutRecentCreations() {
        let app = launch(["-screen", "profile", "-plan", "gold", "-credits", "daily=8,purchased=4", "-seedCreations"])
        XCTAssertTrue(element(app, "profile.guest").waitForExistence(timeout: 10))
        XCTAssertEqual(element(app, "profile.balance").label, "12")
        XCTAssertEqual(element(app, "profile.breakdown").label, "8 daily · 4 purchased")
        XCTAssertTrue(element(app, "profile.plan").label.hasPrefix("Gold · renews "))
        XCTAssertTrue(element(app, "profile.apple").exists, "guests see Sign in with Apple")
        XCTAssertFalse(app.staticTexts["Recent creations"].exists, "no Recent creations on Profile")
        XCTAssertFalse(element(app, "profile.deleteData").exists, "delete actions live in Account & data")
        XCTAssertFalse(element(app, "profile.deleteAccount").exists)
        app.swipeUp()
        XCTAssertTrue(element(app, "profile.version").waitForExistence(timeout: 3))
        sleep(1)
        shot("s8-profile-settings")
    }

    func testDeleteMyDataClearsCreationsButKeepsCredits() {
        let app = launch(["-screen", "profile", "-plan", "gold", "-credits", "daily=8,purchased=4", "-seedCreations"])
        XCTAssertTrue(element(app, "profile.guest").waitForExistence(timeout: 10))
        openAccountData(app)
        let delete = element(app, "profile.deleteData")
        waitFor(delete, "hittable == true")
        delete.tap()
        XCTAssertTrue(element(app, "delete.title").waitForExistence(timeout: 5))
        element(app, "delete.confirm").tap()
        XCTAssertTrue(app.staticTexts["Your data was deleted"].waitForExistence(timeout: 5))
        sleep(2)   // the toast
        element(app, "accountData.back").tap()
        XCTAssertTrue(element(app, "profile.balance").waitForExistence(timeout: 5))
        app.swipeDown()
        XCTAssertEqual(element(app, "profile.balance").label, "12", "credits stay")
        XCTAssertTrue(element(app, "profile.plan").label.hasPrefix("Gold"), "plan stays")
        app.swipeDown(velocity: .fast)   // close the sheet
        let tab = app.buttons.matching(NSPredicate(format: "label == 'Creations'")).firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 5))
        tab.tap()
        XCTAssertTrue(element(app, "creations.empty").waitForExistence(timeout: 5))
    }

    func testClearAllSheetShowsNewCopy() {
        let app = launch(["-screen", "creations", "-seedCreations", "-clearSheet"])
        XCTAssertTrue(element(app, "clear.title").waitForExistence(timeout: 10))
        XCTAssertEqual(element(app, "clear.title").label, "Clear all history?")
        let body = "This deletes your creation history and any results still stored online. Photos you've saved to your Photos app stay there. Creations in progress will still finish."
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label == %@", body)).firstMatch.exists)
        XCTAssertEqual(element(app, "clear.confirm").label, "Clear history")
        XCTAssertEqual(element(app, "clear.cancel").label, "Cancel")
    }
}

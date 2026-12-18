import XCTest

/// Step 8: onboarding → paywall → Starter offer, buying Gold, the credit gate (paywall or packs, then straight on),
/// Profile, Delete my data, and the Clear all copy. With `TEST_RUNNER_LUMO_SHOTS_DIR=<abs path>` the purchase toast
/// and the Profile settings are saved as screenshots.
final class PurchasesUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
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

    func testFirstLaunchOnboardingPaywallStarterNoThanks() {
        let app = launch(["-resetOnboarding"])
        XCTAssertTrue(element(app, "onboarding.title").waitForExistence(timeout: 10))
        element(app, "onboarding.continue").tap()
        XCTAssertTrue(element(app, "onboarding.gender.title").waitForExistence(timeout: 5))
        element(app, "onboarding.gender.continue").tap()
        XCTAssertTrue(element(app, "paywall.title").waitForExistence(timeout: 5))
        let close = element(app, "paywall.close")
        waitFor(close, "hittable == true", timeout: 6)   // appears after 2 s
        close.tap()
        XCTAssertTrue(element(app, "starter.title").waitForExistence(timeout: 5), "first close offers the Starter pack")
        element(app, "starter.noThanks").tap()
        XCTAssertTrue(element(app, "home.credits").waitForExistence(timeout: 5), "No thanks lands on AI Create")
        XCTAssertFalse(element(app, "paywall.title").exists)
        XCTAssertFalse(element(app, "onboarding.title").exists)
    }

    func testSecondLaunchSkipsOnboarding() {
        var app = launch(["-resetOnboarding"])
        XCTAssertTrue(element(app, "onboarding.continue").waitForExistence(timeout: 10))
        element(app, "onboarding.continue").tap()
        XCTAssertTrue(element(app, "onboarding.gender.title").waitForExistence(timeout: 5))
        element(app, "onboarding.gender.continue").tap()
        XCTAssertTrue(element(app, "paywall.title").waitForExistence(timeout: 5))
        app.terminate()
        app = launch([])
        XCTAssertTrue(element(app, "home.credits").waitForExistence(timeout: 10))
        XCTAssertFalse(element(app, "onboarding.title").exists)
    }

    func testBuyGoldShowsToastAndTenCredits() {
        let app = launch(["-screen", "paywall", "-credits", "0"])
        XCTAssertTrue(element(app, "paywall.title").waitForExistence(timeout: 10))
        XCTAssertEqual(element(app, "paywall.finePrint").label, "First week $6.99, then $9.99/week. Cancel anytime.")
        element(app, "paywall.continue").tap()
        XCTAssertTrue(app.staticTexts["Gold is active"].waitForExistence(timeout: 5))
        shot("s8-purchase-toast")
        let credits = element(app, "home.credits")
        XCTAssertTrue(credits.waitForExistence(timeout: 6))
        waitFor(credits, "label == '10 credits'")
    }

    func testOutOfCreditsWithPlanOpensPacksThenGenerates() {
        let app = launch(["-screen", "confirmPhoto", "-mockPhoto", "-plan", "gold", "-credits", "daily=0,purchased=0"])
        let create = element(app, "confirm.create")
        XCTAssertTrue(create.waitForExistence(timeout: 10))
        XCTAssertEqual(create.label, "Generate · 1 credit")
        XCTAssertEqual(element(app, "confirm.credits").label, "0 credits")
        create.tap()
        XCTAssertTrue(element(app, "packs.title").waitForExistence(timeout: 5), "with a plan the gate opens Credit packs")
        XCTAssertFalse(element(app, "packs.pro").exists, "no Pro link with a plan")
        element(app, "packs.buy").tap()
        XCTAssertTrue(element(app, "generating.title").waitForExistence(timeout: 10), "generation starts after the purchase")
    }

    func testNoPlanGenerateOpensPaywall() {
        let app = launch(["-screen", "lookDetail", "-mockPhoto", "-credits", "0"])
        let choose = element(app, "lookDetail.choosePhoto")
        XCTAssertTrue(choose.waitForExistence(timeout: 10))
        choose.tap()
        XCTAssertTrue(element(app, "paywall.title").waitForExistence(timeout: 5))
    }

    func testProfileShowsGuestCreditsAndRecentCreations() {
        let app = launch(["-screen", "profile", "-plan", "gold", "-credits", "daily=8,purchased=4", "-seedCreations"])
        XCTAssertTrue(element(app, "profile.guest").waitForExistence(timeout: 10))
        XCTAssertEqual(element(app, "profile.balance").label, "12")
        XCTAssertEqual(element(app, "profile.breakdown").label, "8 daily · 4 purchased")
        XCTAssertTrue(element(app, "profile.plan").label.hasPrefix("Gold · renews "))
        XCTAssertEqual(all(app, "profile.recent").count, 3)
        XCTAssertTrue(element(app, "profile.apple").exists, "guests see Sign in with Apple")
        app.swipeUp()
        XCTAssertTrue(element(app, "profile.version").waitForExistence(timeout: 3))
        sleep(1)
        shot("s8-profile-settings")
    }

    func testDeleteMyDataClearsCreationsButKeepsCredits() {
        let app = launch(["-screen", "profile", "-plan", "gold", "-credits", "daily=8,purchased=4", "-seedCreations"])
        XCTAssertTrue(element(app, "profile.guest").waitForExistence(timeout: 10))
        XCTAssertEqual(all(app, "profile.recent").count, 3)
        app.swipeUp()
        let delete = element(app, "profile.deleteData")
        waitFor(delete, "hittable == true")
        delete.tap()
        XCTAssertTrue(element(app, "delete.title").waitForExistence(timeout: 5))
        element(app, "delete.confirm").tap()
        XCTAssertTrue(app.staticTexts["Your data was deleted"].waitForExistence(timeout: 5))
        XCTAssertEqual(all(app, "profile.recent").count, 0)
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

import XCTest

/// The website links: Paywall Terms of Use / Privacy Policy and Profile Privacy / Terms of use open in-app Safari
/// (lumo.syarix.com); Help & support offers the support page and Email us. Safari's page itself is out of the app's
/// hierarchy, so the tests check that the screen is covered and that swiping Safari away returns to it.
final class LegalLinksUITests: XCTestCase {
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

    private func reveal(_ app: XCUIApplication, _ element: XCUIElement) {
        for _ in 0..<5 where !element.isHittable { app.swipeUp() }
        XCTAssertTrue(element.isHittable, "\(element) not reachable")
    }

    /// Taps `link`, expects Safari to cover `anchor` (an element of the screen underneath), closes it again.
    private func opensSafari(_ app: XCUIApplication, link: String, anchor: String) {
        let button = element(app, link)
        reveal(app, button)
        button.tap()
        let covered = NSPredicate(format: "isHittable == false")
        expectation(for: covered, evaluatedWith: element(app, anchor))
        waitForExpectations(timeout: 10)
        // Safari's controls live in another process (not in this hierarchy): close it by swiping the sheet down.
        sleep(2)
        let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12))
        top.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)))
        expectation(for: NSPredicate(format: "isHittable == true"), evaluatedWith: element(app, anchor))
        waitForExpectations(timeout: 10)
    }

    func testPaywallTermsAndPrivacyOpenInSafari() {
        let app = launch(["-screen", "paywall"])
        XCTAssertTrue(element(app, "paywall.title").waitForExistence(timeout: 10))
        opensSafari(app, link: "paywall.terms", anchor: "paywall.terms")
        opensSafari(app, link: "paywall.privacy", anchor: "paywall.privacy")
    }

    func testProfilePrivacyAndTermsOpenInSafari() {
        let app = launch(["-screen", "profile"])
        XCTAssertTrue(element(app, "profile.guest").waitForExistence(timeout: 10))
        XCTAssertEqual(element(app, "profile.privacy").label, "Privacy")
        opensSafari(app, link: "profile.privacy", anchor: "profile.privacy")
        XCTAssertFalse(element(app, "privacy.title").exists, "Privacy opens the website, not the consent sheet")
        opensSafari(app, link: "profile.terms", anchor: "profile.terms")
    }

    func testHelpAndSupportOffersThePageAndEmail() {
        let app = launch(["-screen", "profile"])
        XCTAssertTrue(element(app, "profile.guest").waitForExistence(timeout: 10))
        let row = element(app, "profile.support")
        reveal(app, row)
        row.tap()
        XCTAssertTrue(element(app, "support.title").waitForExistence(timeout: 5))
        XCTAssertTrue(element(app, "support.email").exists)
        opensSafari(app, link: "support.page", anchor: "support.page")
        element(app, "support.cancel").tap()
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: element(app, "support.title"))
        waitForExpectations(timeout: 5)
    }

    func testConsentMovedToAccountAndData() {
        let app = launch(["-screen", "profile", "-accountData"])
        let row = element(app, "accountData.consent")
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        XCTAssertTrue(element(app, "privacy.title").waitForExistence(timeout: 5))
        XCTAssertTrue(element(app, "privacy.withdraw").exists)
    }
}

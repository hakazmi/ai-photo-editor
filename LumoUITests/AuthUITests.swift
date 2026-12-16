import XCTest

/// B3b with a mock Apple sign-in (`-mockAppleSignIn`: Apple's sheet can't be automated): Profile guest → signed in →
/// sign out, "Keep your credits safe" after a guest's credit purchase (once per purchase), and the Creations backup
/// banner (guests only). With `TEST_RUNNER_LUMO_SHOTS_DIR=<abs path>` the new screens are saved as screenshots.
final class AuthUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    private func launch(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = arguments + ["-reduceMotion", "YES", "-mockAppleSignIn"]
        app.launch()
        return app
    }

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id]
    }

    private func shot(_ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["LUMO_SHOTS_DIR"], !dir.isEmpty else { return }
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
    }

    private func waitGone(_ element: XCUIElement, timeout: TimeInterval = 5) {
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: element)
        waitForExpectations(timeout: timeout)
    }

    func testGuestSignsInFromProfileThenSignsOut() {
        let app = launch(["-screen", "profile"])
        XCTAssertTrue(element(app, "profile.guest").waitForExistence(timeout: 10))
        XCTAssertFalse(element(app, "profile.signOut").exists)
        sleep(1)
        shot("b3b-profile-guest")

        element(app, "profile.apple").firstMatch.tap()
        let account = element(app, "profile.account")
        XCTAssertTrue(account.waitForExistence(timeout: 5))
        XCTAssertTrue(account.label.contains("Alex Morgan"), account.label)
        XCTAssertTrue(element(app, "profile.signedInWith").exists)
        XCTAssertFalse(element(app, "profile.guest").exists)
        sleep(2)   // the "Signed in" toast fades
        shot("b3b-profile-signedin")

        element(app, "profile.signOut").tap()
        XCTAssertTrue(element(app, "signOut.title").waitForExistence(timeout: 5))
        sleep(1)
        shot("b3b-signout-sheet")
        element(app, "signOut.confirm").tap()
        XCTAssertTrue(element(app, "profile.guest").waitForExistence(timeout: 5), "back to a new guest")
        XCTAssertFalse(element(app, "profile.account").exists)
    }

    func testSignedInProfileKeepsDeleteAccount() {
        let app = launch(["-screen", "profile", "-signedIn"])
        XCTAssertTrue(element(app, "profile.account").waitForExistence(timeout: 10))
        let delete = element(app, "profile.deleteAccount")
        for _ in 0..<4 where !delete.isHittable { app.swipeUp() }
        XCTAssertTrue(delete.isHittable, "signed-in users can delete their account")
    }

    func testSignedInLaunchShowsTheAccount() {
        let app = launch(["-screen", "profile", "-signedIn"])
        XCTAssertTrue(element(app, "profile.account").waitForExistence(timeout: 10))
        XCTAssertFalse(element(app, "profile.apple").exists)
    }

    func testKeepCreditsSheetAppearsOncePerGuestPurchase() {
        let app = launch(["-screen", "profile", "-plan", "plus"])
        XCTAssertTrue(element(app, "profile.guest").waitForExistence(timeout: 10))
        element(app, "profile.getMore").tap()
        XCTAssertTrue(element(app, "packs.title").waitForExistence(timeout: 5))
        element(app, "packs.buy").tap()
        let title = element(app, "keepCredits.title")
        XCTAssertTrue(title.waitForExistence(timeout: 8), "a guest who bought credits is asked once")
        sleep(1)
        shot("b3b-keep-credits-sheet")
        element(app, "keepCredits.notNow").tap()
        waitGone(title)

        // Opening packs again and closing without buying: no prompt.
        element(app, "profile.getMore").tap()
        XCTAssertTrue(element(app, "packs.title").waitForExistence(timeout: 5))
        app.swipeDown(velocity: .fast)
        waitGone(element(app, "packs.title"))
        sleep(2)
        XCTAssertFalse(title.exists, "no purchase → no prompt")

        // A second purchase asks again; signing in from the sheet closes it and Profile shows the account.
        element(app, "profile.getMore").tap()
        XCTAssertTrue(element(app, "packs.title").waitForExistence(timeout: 5))
        element(app, "packs.buy").tap()
        XCTAssertTrue(title.waitForExistence(timeout: 8))
        element(app, "keepCredits.apple").firstMatch.tap()
        waitGone(title)
        XCTAssertTrue(element(app, "profile.account").waitForExistence(timeout: 5))
    }

    func testSignedInBuyerIsNotAsked() {
        let app = launch(["-screen", "profile", "-plan", "plus", "-signedIn"])
        XCTAssertTrue(element(app, "profile.account").waitForExistence(timeout: 10))
        element(app, "profile.getMore").tap()
        XCTAssertTrue(element(app, "packs.title").waitForExistence(timeout: 5))
        element(app, "packs.buy").tap()
        waitGone(element(app, "packs.title"), timeout: 8)
        sleep(2)
        XCTAssertFalse(element(app, "keepCredits.title").exists)
    }

    func testCreationsBackupBannerForGuestsOnly() {
        var app = launch(["-screen", "creations", "-seedCreations"])
        let banner = element(app, "creations.backupBanner")
        XCTAssertTrue(banner.waitForExistence(timeout: 10))
        sleep(1)
        shot("b3b-creations-banner")
        element(app, "creations.backupBanner.dismiss").tap()
        waitGone(banner)
        app.terminate()

        app = launch(["-screen", "creations", "-seedCreations", "-backupBannerDismissed"])
        XCTAssertTrue(element(app, "creations.section.history").waitForExistence(timeout: 10))
        XCTAssertFalse(element(app, "creations.backupBanner").exists, "dismissed: hidden for 7 days")
        app.terminate()

        app = launch(["-screen", "creations", "-seedCreations", "-signedIn"])
        XCTAssertTrue(element(app, "creations.section.history").waitForExistence(timeout: 10))
        XCTAssertFalse(element(app, "creations.backupBanner").exists, "signed-in users don't see it")
    }

    func testBannerSignInHidesIt() {
        let app = launch(["-screen", "creations", "-seedCreations"])
        XCTAssertTrue(element(app, "creations.backupBanner").waitForExistence(timeout: 10))
        element(app, "creations.backupBanner.signIn").firstMatch.tap()
        waitGone(element(app, "creations.backupBanner"))
    }
}

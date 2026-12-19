import XCTest

/// Sign in with Apple with a mock Apple sign-in (`-mockAppleSignIn`: Apple's sheet can't be automated): Profile guest →
/// signed in → sign out (creations stay on this phone), "Keep your credits safe" after a guest's credit purchase (once
/// per purchase), and no backup banner in Creations (the cloud library is off). With `TEST_RUNNER_LUMO_SHOTS_DIR=<abs
/// path>` the screens are saved as screenshots.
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
        let app = launch(["-screen", "profile", "-seedCreations"])
        XCTAssertTrue(element(app, "profile.guest").waitForExistence(timeout: 10))
        XCTAssertFalse(element(app, "profile.signOut").exists)
        sleep(1)
        shot("b3b-profile-guest")

        element(app, "profile.apple").firstMatch.tap()
        let account = element(app, "profile.account")
        XCTAssertTrue(account.waitForExistence(timeout: 5))
        XCTAssertTrue(account.label.contains("Alex Morgan"), account.label)
        XCTAssertEqual(element(app, "profile.signedInWith").label, "Signed in with Apple")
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
        sleep(2)   // the "Signed out" toast
        app.swipeDown(velocity: .fast)   // close Profile
        let tab = app.buttons.matching(NSPredicate(format: "label == 'Creations'")).firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 5))
        tab.tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'creation.'"))
            .firstMatch.waitForExistence(timeout: 5), "creations stay on this phone")
        XCTAssertFalse(element(app, "creations.empty").exists)
    }

    func testSignedInProfileKeepsDeleteAccount() {
        let app = launch(["-screen", "profile", "-signedIn"])
        XCTAssertTrue(element(app, "profile.account").waitForExistence(timeout: 10))
        let row = element(app, "profile.accountData")
        for _ in 0..<4 where !row.isHittable { app.swipeUp() }
        row.tap()
        let delete = element(app, "profile.deleteAccount")
        XCTAssertTrue(delete.waitForExistence(timeout: 5))
        for _ in 0..<4 where !delete.isHittable { app.swipeUp() }
        XCTAssertTrue(delete.isHittable, "signed-in users can delete their account")
    }

    private func openAccountData(_ app: XCUIApplication) {
        let row = element(app, "profile.accountData")
        for _ in 0..<4 where !row.isHittable { app.swipeUp() }
        row.tap()
        XCTAssertTrue(element(app, "accountData.title").waitForExistence(timeout: 5))
    }

    /// Profile → Settings → Account & data: both delete buttons reach their confirmation (cancelled, nothing deleted).
    /// No plan ever: no subscription note or Manage subscription link.
    func testAccountAndDataReachesBothDeleteConfirmations() {
        let app = launch(["-screen", "profile", "-seedCreations"])
        XCTAssertTrue(element(app, "profile.guest").waitForExistence(timeout: 10))
        openAccountData(app)
        XCTAssertTrue(element(app, "accountData.privacyNote").exists, "the retention text lives here")
        XCTAssertFalse(element(app, "accountData.manage").exists, "no plan: no subscription note")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Deleting your account'")).firstMatch.exists)
        element(app, "profile.deleteData").tap()
        XCTAssertTrue(element(app, "delete.title").waitForExistence(timeout: 5))
        element(app, "delete.cancel").tap()
        XCTAssertTrue(element(app, "accountData.title").waitForExistence(timeout: 5))
        let account = element(app, "profile.deleteAccount")
        XCTAssertTrue(account.waitForExistence(timeout: 5))
        for _ in 0..<4 where !account.isHittable { app.swipeUp() }
        account.tap()
        XCTAssertTrue(element(app, "deleteAccount.title").waitForExistence(timeout: 5))
        element(app, "deleteAccount.cancel").tap()
        XCTAssertTrue(element(app, "accountData.title").waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Your account was deleted"].exists, "nothing deleted")
        element(app, "accountData.back").tap()
        XCTAssertTrue(element(app, "profile.balance").waitForExistence(timeout: 5), "back to Profile")
    }

    /// A subscriber sees the note and the Manage subscription link above Delete account.
    func testAccountAndDataWarnsSubscribersAboutTheirSubscription() {
        let app = launch(["-screen", "profile", "-plan", "plus"])
        XCTAssertTrue(element(app, "profile.guest").waitForExistence(timeout: 10))
        openAccountData(app)
        XCTAssertTrue(element(app, "accountData.manage").exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Deleting your account does not cancel'"))
            .firstMatch.exists)
        XCTAssertTrue(element(app, "profile.deleteData").exists)
        XCTAssertTrue(element(app, "profile.deleteAccount").exists)
    }

    func testSignedInLaunchShowsTheAccount() {
        let app = launch(["-screen", "profile", "-signedIn"])
        XCTAssertTrue(element(app, "profile.account").waitForExistence(timeout: 10))
        XCTAssertFalse(element(app, "profile.apple").exists)
    }

    func testProtectCreditsSheetOnceAfterAGuestsFirstPurchase() {
        let app = launch(["-screen", "profile", "-plan", "plus"])
        XCTAssertTrue(element(app, "profile.guest").waitForExistence(timeout: 10))
        element(app, "profile.getMore").tap()
        XCTAssertTrue(element(app, "paywall.title").waitForExistence(timeout: 5))
        element(app, "paywall.pack.pack_40").tap()
        element(app, "paywall.continue").tap()
        let title = element(app, "keepCredits.title")
        XCTAssertTrue(title.waitForExistence(timeout: 8), "a guest's first purchase asks once")
        sleep(1)
        shot("b3b-keep-credits-sheet")
        element(app, "keepCredits.notNow").tap()
        waitGone(title)

        // A second purchase doesn't ask again.
        element(app, "profile.getMore").tap()
        XCTAssertTrue(element(app, "paywall.title").waitForExistence(timeout: 5))
        element(app, "paywall.pack.pack_40").tap()
        element(app, "paywall.continue").tap()
        waitGone(element(app, "paywall.title"), timeout: 8)
        sleep(2)
        XCTAssertFalse(title.exists, "only after the first purchase")
    }

    func testProtectCreditsSheetSignsInWithApple() {
        let app = launch(["-screen", "profile", "-plan", "plus"])
        XCTAssertTrue(element(app, "profile.guest").waitForExistence(timeout: 10))
        element(app, "profile.getMore").tap()
        XCTAssertTrue(element(app, "paywall.title").waitForExistence(timeout: 5))
        element(app, "paywall.pack.pack_40").tap()
        element(app, "paywall.continue").tap()
        let title = element(app, "keepCredits.title")
        XCTAssertTrue(title.waitForExistence(timeout: 8))
        element(app, "keepCredits.apple").firstMatch.tap()
        waitGone(title)
        XCTAssertTrue(element(app, "profile.account").waitForExistence(timeout: 5))
    }

    func testSignedInBuyerIsNotAsked() {
        let app = launch(["-screen", "profile", "-plan", "plus", "-signedIn"])
        XCTAssertTrue(element(app, "profile.account").waitForExistence(timeout: 10))
        element(app, "profile.getMore").tap()
        XCTAssertTrue(element(app, "paywall.title").waitForExistence(timeout: 5))
        element(app, "paywall.pack.pack_40").tap()
        element(app, "paywall.continue").tap()
        waitGone(element(app, "paywall.title"), timeout: 8)
        sleep(2)
        XCTAssertFalse(element(app, "keepCredits.title").exists)
    }

    /// Supabase reports the refresh token invalid for a guest with purchased credits: asked first, never silently
    /// replaced; "Not now" starts a new guest.
    func testSessionExpiredWithCreditsAsksBeforeANewGuest() {
        let app = launch(["-screen", "profile", "-simulateSessionExpired"])
        let title = element(app, "sessionExpired.title")
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Sign in with Apple to keep your credits."].exists)
        XCTAssertTrue(element(app, "sessionExpired.apple").exists)
        sleep(1)
        shot("b4-session-expired")
        element(app, "sessionExpired.notNow").tap()
        waitGone(title)
        XCTAssertTrue(element(app, "profile.guest").waitForExistence(timeout: 5))
    }

    func testSessionExpiredSignInWithApple() {
        let app = launch(["-screen", "profile", "-simulateSessionExpired"])
        let title = element(app, "sessionExpired.title")
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        element(app, "sessionExpired.apple").firstMatch.tap()
        waitGone(title)
        XCTAssertTrue(element(app, "profile.account").waitForExistence(timeout: 5), "signed in, not a new guest")
    }

    func testSessionExpiredWithoutCreditsIsReplacedQuietly() {
        let app = launch(["-screen", "profile", "-credits", "0", "-simulateSessionExpired"])
        XCTAssertTrue(element(app, "profile.guest").waitForExistence(timeout: 10))
        sleep(2)
        XCTAssertFalse(element(app, "sessionExpired.title").exists, "nothing to lose: no prompt")
    }

    func testCreationsHasNoBackupBanner() {
        let app = launch(["-screen", "creations", "-seedCreations"])
        XCTAssertTrue(element(app, "creations.section.inProgress").waitForExistence(timeout: 10))
        XCTAssertFalse(element(app, "creations.backupBanner").exists, "the cloud library is off: no backup banner")
    }
}

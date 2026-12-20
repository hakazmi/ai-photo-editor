import XCTest

/// B4: the AI consent screen (asked once, before the first photo is sent), Not now / Agree, Profile → Account & data → AI photo consent →
/// Withdraw consent, Filters without consent, and the 3-day notices (Generating line, the two Creations cards).
/// `-resetConsent` starts without consent (other `-screen` launches start with it). With
/// `TEST_RUNNER_LUMO_SHOTS_DIR=<abs path>` the screens are saved as screenshots.
final class ConsentUITests: XCTestCase {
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

    private func shot(_ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["LUMO_SHOTS_DIR"], !dir.isEmpty else { return }
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
    }

    private func waitGone(_ element: XCUIElement, timeout: TimeInterval = 5) {
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: element)
        waitForExpectations(timeout: timeout)
    }

    func testNotNowStopsTheLookAndAsksAgain() {
        let app = launch(["-screen", "lookDetail", "-mockPhoto", "-resetConsent"])
        let choose = element(app, "lookDetail.choosePhoto")
        XCTAssertTrue(choose.waitForExistence(timeout: 10))
        choose.tap()
        let title = element(app, "consent.title")
        XCTAssertTrue(title.waitForExistence(timeout: 5), "asked before any photo is sent")
        XCTAssertEqual(title.label, "Your photo and AI")
        XCTAssertTrue(app.staticTexts["To create your look, your photo is sent to Google's AI (Gemini)."].exists)
        XCTAssertTrue(app.staticTexts["Results are kept on our servers for 3 days so they reach your phone, then deleted."].exists)
        XCTAssertTrue(element(app, "consent.privacy").exists)
        sleep(1)
        shot("b4-consent")
        element(app, "consent.notNow").tap()
        waitGone(title)
        XCTAssertFalse(element(app, "confirm.credits").exists, "Not now: the AI action doesn't run")
        choose.tap()
        XCTAssertTrue(title.waitForExistence(timeout: 5), "the next AI attempt asks again")
    }

    func testAgreeContinuesToTheLook() {
        let app = launch(["-screen", "lookDetail", "-mockPhoto", "-resetConsent"])
        let choose = element(app, "lookDetail.choosePhoto")
        XCTAssertTrue(choose.waitForExistence(timeout: 10))
        choose.tap()
        XCTAssertTrue(element(app, "consent.title").waitForExistence(timeout: 5))
        element(app, "consent.agree").tap()
        XCTAssertTrue(element(app, "confirm.credits").waitForExistence(timeout: 5), "Agree runs the waiting action")
        XCTAssertFalse(element(app, "consent.title").exists)
    }

    /// Asked once per install: after Agree, later AI actions (same launch and the next launches) don't ask again;
    /// after Withdraw they do. `-keepConsent` uses the stored consent like a normal launch.
    func testConsentIsAskedOnceNotOnEveryAIAction() {
        var app = launch(["-screen", "lookDetail", "-mockPhoto", "-resetConsent"])
        element(app, "lookDetail.choosePhoto").tap()
        XCTAssertTrue(element(app, "consent.title").waitForExistence(timeout: 5))
        element(app, "consent.agree").tap()
        XCTAssertTrue(element(app, "confirm.credits").waitForExistence(timeout: 5))
        app.terminate()

        for _ in 0..<2 {   // two more launches, an AI action each time
            app = launch(["-screen", "lookDetail", "-mockPhoto", "-keepConsent"])
            let choose = element(app, "lookDetail.choosePhoto")
            XCTAssertTrue(choose.waitForExistence(timeout: 10))
            choose.tap()
            XCTAssertTrue(element(app, "confirm.credits").waitForExistence(timeout: 5), "straight to the look")
            XCTAssertFalse(element(app, "consent.title").exists, "not asked again")
            app.terminate()
        }

        app = launch(["-screen", "profile", "-keepConsent", "-privacySheet"])
        XCTAssertTrue(element(app, "privacy.withdraw").waitForExistence(timeout: 10))
        element(app, "privacy.withdraw").tap()
        app.terminate()
        app = launch(["-screen", "lookDetail", "-mockPhoto", "-keepConsent"])
        element(app, "lookDetail.choosePhoto").tap()
        XCTAssertTrue(element(app, "consent.title").waitForExistence(timeout: 5), "asked again after withdrawing")
    }

    func testRegenerateAsksForConsentToo() {
        let app = launch(["-screen", "result", "-mockPhoto", "-resetConsent"])
        let regenerate = app.buttons["Regenerate · 1 credit"]
        XCTAssertTrue(regenerate.waitForExistence(timeout: 10))
        regenerate.tap()
        XCTAssertTrue(element(app, "consent.title").waitForExistence(timeout: 5))
        element(app, "consent.notNow").tap()
        XCTAssertTrue(element(app, "result.save").exists, "still on Result")
    }

    func testWithdrawInProfileThenAIAsksAgain() {
        let app = launch(["-screen", "profile"])
        XCTAssertTrue(element(app, "profile.guest").waitForExistence(timeout: 10))
        let accountData = element(app, "profile.accountData")
        for _ in 0..<4 where !accountData.isHittable { app.swipeUp() }
        accountData.tap()
        let row = element(app, "accountData.consent")
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.label.contains("AI photo consent"))
        sleep(1)
        shot("b4-profile-privacy-row")
        row.tap()
        XCTAssertTrue(element(app, "privacy.title").waitForExistence(timeout: 5))
        XCTAssertTrue(element(app, "consent.privacy").exists, "Privacy Policy link")
        sleep(1)
        shot("b4-privacy-sheet")
        element(app, "privacy.withdraw").tap()
        XCTAssertTrue(element(app, "privacy.status").label.contains("haven't agreed"))
        XCTAssertFalse(element(app, "privacy.withdraw").exists)
        element(app, "privacy.done").tap()
        waitGone(element(app, "privacy.title"))
        element(app, "accountData.back").tap()
        XCTAssertTrue(element(app, "profile.close").waitForExistence(timeout: 5))
        element(app, "profile.close").tap()

        let card = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'lookCard.'")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5))
        card.tap()
        let choose = element(app, "lookDetail.choosePhoto")
        XCTAssertTrue(choose.waitForExistence(timeout: 5))
        choose.tap()
        XCTAssertTrue(element(app, "consent.title").waitForExistence(timeout: 5), "AI features ask again")
    }

    func testFiltersWorkWithoutConsent() {
        let app = launch(["-screen", "filters", "-mockPhoto", "-resetConsent"])
        let choose = element(app, "filters.choosePhoto")
        XCTAssertTrue(choose.waitForExistence(timeout: 10))
        choose.tap()
        XCTAssertTrue(element(app, "editor.save").waitForExistence(timeout: 10), "the editor opens")
        XCTAssertFalse(element(app, "consent.title").exists)
    }

    // MARK: 3-day notices

    func testGeneratingShowsTheThreeDayLine() {
        let app = launch(["-screen", "generating", "-mockPhoto", "-mockDuration", "3600"])
        XCTAssertTrue(element(app, "generating.title").waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["You can leave the app. Your look will be in Creations. Open Lumo within 3 days to get it."]
            .waitForExistence(timeout: 3))
        sleep(1)
        shot("b4-generating")
    }

    func testCreationsNoticeCards() {
        let app = launch(["-screen", "creations", "-seedUnsaved", "-mockDuration", "3600"])
        XCTAssertTrue(element(app, "creations.section.inProgress").waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Making your look…"].waitForExistence(timeout: 3))
        let unsaved = element(app, "creation.unsaved")
        XCTAssertTrue(unsaved.waitForExistence(timeout: 3))
        XCTAssertEqual(unsaved.label, "Ready · connect to save · 2 days left")
        sleep(1)
        shot("b4-creations-cards")
    }
}

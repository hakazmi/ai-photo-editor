import XCTest

/// Creations tab with SwiftData persistence: seeded sections, badge, swipe delete + Undo, Clear all, empty state,
/// failed card Retry, a full mock generation to Saved, and resuming after a relaunch.
/// Saving needs Photos add access: `xcrun simctl privacy booted grant photos-add com.syarix.lumo` (an alert
/// handler also accepts the prompt).
final class CreationsUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    private func launch(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        // The guest backup banner (AuthUITests) would push rows off a small screen.
        app.launchArguments = arguments + ["-reduceMotion", "YES", "-backupBannerDismissed"]
        app.launch()
        return app
    }

    private func seeded() -> XCUIApplication {
        launch(["-screen", "creations", "-seedCreations"])
    }

    private func all(_ app: XCUIApplication, _ id: String) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(identifier: id)
    }

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id]
    }

    private func creationsTab(_ app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label == 'Creations'")).firstMatch
    }

    private func waitFor(_ element: XCUIElement, _ format: String, timeout: TimeInterval = 10) {
        expectation(for: NSPredicate(format: format), evaluatedWith: element)
        waitForExpectations(timeout: timeout)
    }

    func testSeededShowsThreeSectionsInOrder() {
        let app = seeded()
        let progress = element(app, "creations.section.inProgress")
        let ready = element(app, "creations.section.ready")
        let history = element(app, "creations.section.history")
        XCTAssertTrue(progress.waitForExistence(timeout: 10))
        XCTAssertTrue(ready.exists)
        XCTAssertTrue(history.exists)
        XCTAssertLessThan(progress.frame.minY, ready.frame.minY)
        XCTAssertLessThan(ready.frame.minY, history.frame.minY)
        XCTAssertEqual(all(app, "creation.ready").count, 2)
        XCTAssertEqual(creationsTab(app).value as? String, "2 new")
    }

    /// Save on a seeded Ready card: saved to Photos, the card moves to History as "Saved to Photos", badge drops by 1.
    func testSaveOnReadyCardMovesItToHistory() {
        addUIInterruptionMonitor(withDescription: "Photos") { alert in
            for title in ["Allow", "OK", "Allow Full Access"] where alert.buttons[title].exists {
                alert.buttons[title].tap()
                return true
            }
            return false
        }
        let app = seeded()
        let card = all(app, "creation.ready").firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        let name = card.staticTexts.firstMatch.label
        XCTAssertFalse(name.isEmpty)
        XCTAssertEqual(creationsTab(app).value as? String, "2 new")

        let save = card.buttons["creation.save"]
        XCTAssertTrue(save.exists)
        save.tap()
        element(app, "creations.section.inProgress").tap()   // a harmless tap lets the monitor handle a permission alert

        let moved = all(app, "creation.history")
            .matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS 'Saved to Photos'", name)).firstMatch
        XCTAssertTrue(moved.waitForExistence(timeout: 15), "moved to History as Saved to Photos")
        waitFor(moved, "value CONTAINS 'saved'")
        XCTAssertEqual(all(app, "creation.ready").count, 1)
        waitFor(creationsTab(app), "value == '1 new'")
        // With TEST_RUNNER_LUMO_SHOTS_DIR=<abs path>: the list after saving.
        if let dir = ProcessInfo.processInfo.environment["LUMO_SHOTS_DIR"], !dir.isEmpty {
            try? XCUIScreen.main.screenshot().pngRepresentation
                .write(to: URL(fileURLWithPath: dir).appendingPathComponent("creations-save-after.png"))
        }
    }

    func testOpeningReadyCardShowsResultAndDropsBadge() {
        let app = seeded()
        let card = all(app, "creation.ready").firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        card.tap()
        XCTAssertTrue(app.buttons["result.save"].waitForExistence(timeout: 5), "Result")
        app.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(element(app, "creations.section.ready").waitForExistence(timeout: 5))
        waitFor(creationsTab(app), "value == '1 new'")
        XCTAssertEqual(all(app, "creation.ready").count, 1)
    }

    func testSwipeDeleteThenUndo() {
        let app = seeded()
        let readyCards = all(app, "creation.ready")
        XCTAssertTrue(readyCards.firstMatch.waitForExistence(timeout: 10))
        readyCards.firstMatch.swipeLeft()
        let delete = app.buttons["Delete"]
        XCTAssertTrue(delete.waitForExistence(timeout: 5))
        delete.tap()
        waitFor(readyCards.firstMatch, "exists == true")
        XCTAssertEqual(readyCards.count, 1, "deleted")
        let undo = app.buttons["Undo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 3), "Undo toast")
        undo.tap()
        expectation(for: NSPredicate(format: "count == 2"), evaluatedWith: readyCards)
        waitForExpectations(timeout: 5)
    }

    func testClearAllKeepsInProgress() {
        let app = launch(["-screen", "creations", "-seedCreations", "-clearSheet"])
        XCTAssertTrue(element(app, "clear.title").waitForExistence(timeout: 10), "Clear all sheet")
        app.buttons["clear.confirm"].tap()
        waitFor(element(app, "creations.section.history"), "exists == false")
        XCTAssertFalse(element(app, "creations.section.ready").exists)
        XCTAssertTrue(element(app, "creations.section.inProgress").exists, "in progress stays")
        XCTAssertEqual(all(app, "creation.inProgress").count, 1)
        XCTAssertFalse(element(app, "creations.clearAll").exists, "nothing left to clear")
    }

    func testClearAllButtonOpensSheet() {
        let app = seeded()
        let clear = element(app, "creations.clearAll")
        XCTAssertTrue(clear.waitForExistence(timeout: 10))
        clear.tap()
        XCTAssertTrue(element(app, "clear.title").waitForExistence(timeout: 5))
        app.buttons["clear.cancel"].tap()
        waitFor(element(app, "clear.title"), "exists == false")
        XCTAssertTrue(element(app, "creations.section.history").exists, "Cancel keeps everything")
    }

    func testEmptyStateBrowseLooksSwitchesToAICreate() {
        let app = launch(["-screen", "creations", "-resetCreations"])
        XCTAssertTrue(element(app, "creations.empty").waitForExistence(timeout: 10))
        XCTAssertEqual(element(app, "creations.empty").label, "Your AI creations will appear here")
        app.buttons["creations.browse"].tap()
        let cards = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'lookCard.'"))
        XCTAssertTrue(cards.firstMatch.waitForExistence(timeout: 5), "AI Create")
    }

    func testFailedCardShowsRetry() {
        let app = seeded()
        let retry = app.buttons["creation.retry"]
        XCTAssertTrue(retry.waitForExistence(timeout: 10))
        let failedCard = all(app, "creation.history").matching(NSPredicate(format: "value BEGINSWITH 'failed'")).firstMatch
        XCTAssertTrue(failedCard.exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Failed, credit refunded'")).firstMatch.exists)
        if !retry.isHittable { app.swipeUp() }
        retry.tap()
        XCTAssertTrue(app.staticTexts["generating.title"].waitForExistence(timeout: 5), "Retry starts a new generation")
    }

    // MARK: Full flow

    private func createFromFirstLook(_ app: XCUIApplication) {
        let cards = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'lookCard.'"))
        XCTAssertTrue(cards.firstMatch.waitForExistence(timeout: 10))
        (cards.allElementsBoundByIndex.first { $0.isHittable } ?? cards.firstMatch).tap()
        let choose = app.buttons["lookDetail.choosePhoto"]
        XCTAssertTrue(choose.waitForExistence(timeout: 5))
        choose.tap()
        let create = app.buttons["confirm.create"]
        XCTAssertTrue(create.waitForExistence(timeout: 5))
        create.tap()
        XCTAssertTrue(app.staticTexts["generating.title"].waitForExistence(timeout: 5))
        app.buttons["Close"].firstMatch.tap()   // leave: it keeps running
    }

    /// AI Create → Creations: in progress → ready with badge → Result → Save to Photos → back shows Saved.
    func testFullMockGenerationToSaved() {
        addUIInterruptionMonitor(withDescription: "Photos") { alert in
            for title in ["Allow", "OK", "Allow Full Access"] where alert.buttons[title].exists {
                alert.buttons[title].tap()
                return true
            }
            return false
        }
        let app = launch(["-screen", "home", "-mockPhoto", "-resetCreations", "-mockDuration", "8"])
        createFromFirstLook(app)
        creationsTab(app).tap()
        XCTAssertTrue(all(app, "creation.inProgress").firstMatch.waitForExistence(timeout: 5), "in progress")
        XCTAssertTrue(all(app, "creation.ready").firstMatch.waitForExistence(timeout: 30), "ready")
        waitFor(creationsTab(app), "value == '1 new'")

        all(app, "creation.ready").firstMatch.tap()
        let save = app.buttons["result.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        waitFor(save, "isEnabled == true")
        save.tap()
        app.tap()   // lets the interruption monitor handle a permission alert
        waitFor(save, "label CONTAINS 'Saved'", timeout: 15)
        app.buttons["Close"].firstMatch.tap()

        let history = all(app, "creation.history").firstMatch
        XCTAssertTrue(history.waitForExistence(timeout: 5))
        waitFor(history, "value CONTAINS 'saved'")
        XCTAssertTrue(app.staticTexts["Saved"].exists || element(app, "creation.saved").exists)
        XCTAssertEqual(creationsTab(app).value as? String, "", "badge cleared")
    }

    /// Relaunching mid-generation resumes polling: the creation is still in progress, then becomes ready.
    func testRelaunchMidGenerationResumes() {
        var app = launch(["-screen", "home", "-mockPhoto", "-resetCreations", "-mockDuration", "25"])
        createFromFirstLook(app)
        app.terminate()

        app = launch(["-screen", "creations", "-mockDuration", "25"])
        XCTAssertTrue(all(app, "creation.inProgress").firstMatch.waitForExistence(timeout: 10), "still in progress after relaunch")
        XCTAssertTrue(all(app, "creation.ready").firstMatch.waitForExistence(timeout: 45), "resumed and finished")
    }
}

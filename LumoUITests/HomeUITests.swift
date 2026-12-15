import XCTest

/// UI tests for the AI Create (Home) tab. Launch arguments are the DEBUG flags in `Lumo/Debug/DebugLaunch.swift`.
final class HomeUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    private func launch(_ arguments: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-screen", "home"] + arguments
        app.launch()
        return app
    }

    private func gridCards(in app: XCUIApplication) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'lookCard.'"))
    }

    /// The first grid card that is fully on screen (above the floating tab bar).
    private func firstHittableCard(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let cards = gridCards(in: app)
        XCTAssertTrue(cards.firstMatch.waitForExistence(timeout: 10), "no grid cards", file: file, line: line)
        for index in 0..<min(cards.count, 8) {
            let card = cards.element(boundBy: index)
            if card.isHittable { return card }
        }
        app.swipeUp()
        return cards.allElementsBoundByIndex.first { $0.isHittable } ?? cards.firstMatch
    }

    // (a) Scroll down and up; the pinned bar appears once the filter row pins, and the app stays responsive.
    func testScrollingPinsFilterBarAndStaysResponsive() {
        let app = launch()
        let carousel = app.descendants(matching: .any)["home.carousel"]
        let pinnedBar = app.descendants(matching: .any)["home.pinnedBar"]
        XCTAssertTrue(carousel.waitForExistence(timeout: 10))
        XCTAssertFalse(pinnedBar.exists, "pinned bar should be hidden at the top")

        // Swipe until the bar pins: a swipe covers less of the feed on small screens (iPhone SE needs more).
        var swipes = 0
        while swipes < 6, !pinnedBar.waitForExistence(timeout: 1) {
            app.swipeUp()
            swipes += 1
        }
        XCTAssertTrue(pinnedBar.waitForExistence(timeout: 5), "pinned bar should appear after scrolling down (\(swipes) swipes)")

        // Responsive while pinned: switch type from the pinned bar.
        let pinnedEffects = pinnedBar.buttons["Effects"]
        XCTAssertTrue(pinnedEffects.isHittable)
        pinnedEffects.tap()
        XCTAssertTrue(pinnedBar.buttons["Effects"].isSelected)

        // Back to the top: swipe until the bar unpins (at most a few more than it took to get down).
        var swipesBack = 0
        while swipesBack < swipes + 4, pinnedBar.exists {
            app.swipeDown()
            swipesBack += 1
        }
        app.swipeDown()   // unpinned is just under the header: settle fully at the top
        XCTAssertTrue(carousel.waitForExistence(timeout: 5), "carousel back after scrolling up")
        XCTAssertFalse(pinnedBar.exists, "pinned bar hides again at the top")

        // Still responsive at the top: switch back with the full segmented control.
        let templates = expandedSegment(app, "Templates")
        XCTAssertTrue(templates.waitForExistence(timeout: 5))
        templates.tap()
        XCTAssertTrue(expandedSegment(app, "Templates").isSelected)
    }

    /// The large Templates/Effects control under the header (its label includes the subtitle).
    private func expandedSegment(_ app: XCUIApplication, _ title: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title + ", ")).firstMatch
    }

    // (b) Cards rest on AFTER; press-and-hold shows BEFORE; releasing returns to AFTER.
    // `-peekHold 3` keeps BEFORE for 3s after release so the value can be read after `press` returns.
    func testLongPressShowsBeforeWithReduceMotion() {
        assertLongPressPeek(launch(["-reduceMotion", "YES", "-peekHold", "3"]))
    }

    // (b2) The same with the sweep animation running (press-and-hold works for everyone).
    func testLongPressShowsBeforeWhileAnimating() {
        assertLongPressPeek(launch(["-peekHold", "3"]))
    }

    private func assertLongPressPeek(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let card = firstHittableCard(in: app)
        // Resting state is AFTER (static cards: immediately; animated cards: within one 5.5s loop).
        let resting = expectation(for: NSPredicate(format: "value == 'after'"), evaluatedWith: card)
        wait(for: [resting], timeout: 6)

        card.press(forDuration: 1.2)
        XCTAssertEqual(card.value as? String, "before", "press-and-hold shows the BEFORE image", file: file, line: line)

        let backToAfter = expectation(for: NSPredicate(format: "value == 'after'"), evaluatedWith: card)
        wait(for: [backToAfter], timeout: 6)
    }

    // (c) Tapping a grid card opens Look Detail.
    func testTapCardOpensLookDetail() {
        let app = launch(["-reduceMotion", "YES"])
        let card = firstHittableCard(in: app)
        let title = card.label.components(separatedBy: ", ").first ?? ""
        card.tap()

        let detailTitle = app.staticTexts["lookDetail.title"]
        XCTAssertTrue(detailTitle.waitForExistence(timeout: 5), "Look Detail did not open")
        XCTAssertEqual(detailTitle.label, title)
    }

    // (d) VoiceOver: "<title>, Template|Effect" and the button trait.
    func testCardAccessibilityLabelAndButtonTrait() {
        let app = launch(["-reduceMotion", "YES"])
        let cards = gridCards(in: app)
        XCTAssertTrue(cards.firstMatch.waitForExistence(timeout: 10))

        for index in 0..<min(cards.count, 4) {
            let card = cards.element(boundBy: index)
            XCTAssertEqual(card.elementType, .button, "\(card.identifier) should have the button trait")
            let label = card.label
            XCTAssertTrue(
                label.range(of: #"^.+, (Template|Effect)$"#, options: .regularExpression) != nil,
                "unexpected label \(label)"
            )
        }

        expandedSegment(app, "Effects").tap()
        let effectCard = gridCards(in: app).firstMatch
        XCTAssertTrue(effectCard.waitForExistence(timeout: 5))
        XCTAssertTrue(effectCard.label.hasSuffix(", Effect"), "unexpected label \(effectCard.label)")
    }
}

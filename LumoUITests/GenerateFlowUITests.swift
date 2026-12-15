import XCTest

/// End-to-end generate flow against the mock backend (`-mockPhoto` skips the photo picker).
final class GenerateFlowUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    private func launch(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-screen", "home", "-mockPhoto", "-reduceMotion", "YES"] + extra
        app.launch()
        return app
    }

    private func credits(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)["home.credits"]
    }

    /// Opens the first fully visible grid card, picks the mock photo and taps Create.
    private func createFromFirstLook(_ app: XCUIApplication) {
        let cards = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'lookCard.'"))
        XCTAssertTrue(cards.firstMatch.waitForExistence(timeout: 10))
        let card = cards.allElementsBoundByIndex.first { $0.isHittable } ?? cards.firstMatch
        card.tap()

        let choose = app.buttons["lookDetail.choosePhoto"]
        XCTAssertTrue(choose.waitForExistence(timeout: 5), "Look Detail")
        choose.tap()

        XCTAssertTrue(app.staticTexts["confirm.title"].waitForExistence(timeout: 5), "Confirm Photo")
        let create = app.buttons["confirm.create"]
        XCTAssertTrue(create.waitForExistence(timeout: 5))
        create.tap()
    }

    func testGenerateFlowReachesResultAndSpendsOneCredit() {
        let app = launch()
        XCTAssertTrue(credits(app).waitForExistence(timeout: 10))
        XCTAssertEqual(credits(app).label, "12 credits")

        createFromFirstLook(app)

        XCTAssertTrue(app.staticTexts["generating.title"].waitForExistence(timeout: 5), "Generating appears")
        XCTAssertTrue(app.buttons["result.save"].waitForExistence(timeout: 15), "Result appears within 15s")
        XCTAssertTrue(app.buttons["Save"].exists)

        app.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(credits(app).waitForExistence(timeout: 5))
        XCTAssertEqual(credits(app).label, "11 credits")
    }

    func testFailedJobShowsFailureAndRefunds() {
        let app = launch(["-mockFail", "system"])
        XCTAssertTrue(credits(app).waitForExistence(timeout: 10))

        createFromFirstLook(app)

        let title = app.staticTexts["failure.title"]
        XCTAssertTrue(title.waitForExistence(timeout: 15), "Failure state appears")
        XCTAssertEqual(title.label, "Something went wrong")
        XCTAssertEqual(app.staticTexts["failure.message"].label, "Your credits were returned.")
        XCTAssertTrue(app.buttons["failure.retry"].exists, "Try again")

        app.buttons["Back to looks"].tap()
        XCTAssertTrue(credits(app).waitForExistence(timeout: 5))
        XCTAssertEqual(credits(app).label, "12 credits")
    }
}

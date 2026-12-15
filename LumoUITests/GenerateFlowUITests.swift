import XCTest

/// End-to-end generate flow against the mock backend (`-mockPhoto` skips the photo picker).
final class GenerateFlowUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    private func launch(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        // `-resetCreations`: a job another test left running must not be resumed (and refunded) here.
        app.launchArguments = ["-screen", "home", "-mockPhoto", "-reduceMotion", "YES", "-resetCreations"] + extra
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

        app.buttons["result.close"].tap()
        XCTAssertTrue(app.buttons["lookDetail.choosePhoto"].waitForExistence(timeout: 5), "back on Look Detail")
        app.buttons["Back"].firstMatch.tap()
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

    // MARK: Result top bar (a photo taller than the result card used to cover X and Edit)

    /// A 9:16 photo (taller than the result card on every iPhone), written where the app can read it.
    private func tallPhotoPath() throws -> String {
        let size = CGSize(width: 900, height: 1600)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.systemIndigo.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tall-\(UUID().uuidString).jpg")
        try XCTUnwrap(image.jpegData(compressionQuality: 0.8)).write(to: url)
        return url.path
    }

    /// Generates with the tall photo; the mock returns it as the result (like the backend's fake provider).
    private func reachResultWithTallPhoto() throws -> XCUIApplication {
        let app = launch(["-photoPath", try tallPhotoPath(), "-mockEchoPhoto"])
        createFromFirstLook(app)
        XCTAssertTrue(app.buttons["result.save"].waitForExistence(timeout: 15), "Result")
        let save = app.buttons["result.save"]
        let enabled = NSPredicate(format: "isEnabled == true")
        wait(for: [XCTNSPredicateExpectation(predicate: enabled, object: save)], timeout: 10)   // result image loaded
        return app
    }

    func testResultCloseReturnsToLookDetailAndKeepsTheCreation() throws {
        let app = try reachResultWithTallPhoto()
        let close = app.buttons["result.close"]
        XCTAssertTrue(close.isHittable)
        close.tap()
        XCTAssertTrue(app.buttons["lookDetail.choosePhoto"].waitForExistence(timeout: 5), "X goes back to Look Detail")
        XCTAssertFalse(app.buttons["result.save"].exists)

        app.buttons["Back"].firstMatch.tap()
        let creations = app.buttons.matching(NSPredicate(format: "label == 'Creations'")).firstMatch
        XCTAssertTrue(creations.waitForExistence(timeout: 5))
        creations.tap()
        // Opening Result marked it seen, so it is listed under History.
        let saved = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'creation.history'")).firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 5), "the creation stays in Creations")
    }

    func testResultEditOpensTheEditorWithTheResult() throws {
        let app = try reachResultWithTallPhoto()
        let edit = app.buttons["result.editFilters"]
        XCTAssertTrue(edit.isHittable)
        edit.tap()
        XCTAssertTrue(app.buttons["editor.save"].waitForExistence(timeout: 5), "editor opens")
        let photo = app.descendants(matching: .any)["editor.photo"].images["Photo"]
        XCTAssertTrue(photo.waitForExistence(timeout: 10), "the result image is loaded in the editor")
        XCTAssertTrue(app.buttons["Filters"].exists || app.descendants(matching: .any)["editor.tools"].exists)

        app.buttons["editor.back"].tap()
        XCTAssertTrue(app.buttons["result.save"].waitForExistence(timeout: 5), "Back returns to Result")
    }
}

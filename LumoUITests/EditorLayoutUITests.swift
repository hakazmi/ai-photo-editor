import XCTest

/// Editor layout budget: the photo area's share of the screen height on Filters and Adjust (printed as
/// `PHOTO_AREA <tab> <height>pt of <screen>pt = <percent>%`). The area is the same on both tabs; on tall phones
/// (≥ 800pt, e.g. iPhone 17) it is at least 56% of the screen.
final class EditorLayoutUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    private func photoArea(tab: String) -> (area: CGRect, screen: CGRect) {
        let app = XCUIApplication()
        app.launchArguments = ["-screen", "editor", "-mockPhoto", "-filter", "coast", "-tab", tab, "-reduceMotion", "YES"]
        app.launch()
        let photo = app.descendants(matching: .any)["editor.photo"]
        XCTAssertTrue(photo.waitForExistence(timeout: 10))
        XCTAssertTrue(app.descendants(matching: .any)["editor.tools"].waitForExistence(timeout: 5))
        sleep(1)   // layout settles (slider row appears with the filter)
        let area = photo.frame
        let screen = app.windows.firstMatch.frame
        let percent = area.height / screen.height * 100
        print(String(format: "PHOTO_AREA %@ %.0fpt of %.0fpt = %.1f%% (width %.0f of %.0f)",
                     tab, area.height, screen.height, percent, area.width, screen.width))
        app.terminate()
        return (area, screen)
    }

    func testPhotoAreaBudget() {
        let filters = photoArea(tab: "filters")
        let adjust = photoArea(tab: "adjust")
        XCTAssertEqual(filters.area.height, adjust.area.height, accuracy: 1, "same photo size on Filters and Adjust")
        XCTAssertEqual(filters.area.minY, adjust.area.minY, accuracy: 1, "photo doesn't jump between tabs")
        if filters.screen.height >= 800 {
            XCTAssertGreaterThanOrEqual(filters.area.height / filters.screen.height, 0.56, "photo area ≥ 56% on tall phones")
            XCTAssertEqual(filters.area.width, filters.screen.width - 16, accuracy: 1, "full width minus 8pt margins")
        }
    }

    // MARK: Compare (press on the photo, top-bar compare)

    /// `-peekHold 2` keeps the original showing 2 s after release, so the label can be checked after the press.
    private func launchCompare() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-screen", "editor", "-mockPhoto", "-filter", "coast", "-peekHold", "2",
                               "-reduceMotion", "YES"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["editor.photo"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["editor.hold"].exists, "no HOLD button on the photo any more")
        return app
    }

    private func label(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)["editor.originalLabel"]
    }

    func testPressOnPhotoShowsOriginal() {
        let app = launchCompare()
        let photo = app.descendants(matching: .any)["editor.photo"]
        XCTAssertFalse(label(app).exists)
        photo.press(forDuration: 0.6)
        XCTAssertTrue(label(app).waitForExistence(timeout: 2), "Original label while pressing the photo")
        let gone = NSPredicate(format: "exists == false")
        expectation(for: gone, evaluatedWith: label(app))
        waitForExpectations(timeout: 6)   // released: the edit is back
    }

    func testDragOnPhotoDoesNotCompare() {
        let app = launchCompare()
        let photo = app.descendants(matching: .any)["editor.photo"]
        let start = photo.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.5))
        start.press(forDuration: 0.05,
                    thenDragTo: photo.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.5)),
                    withVelocity: .fast, thenHoldForDuration: 0.4)
        XCTAssertFalse(label(app).waitForExistence(timeout: 1), "moving > 10pt cancels the compare")
    }

    func testTopBarCompareShowsOriginal() {
        let app = launchCompare()
        let compare = app.descendants(matching: .any)["editor.compare"]
        XCTAssertTrue(compare.waitForExistence(timeout: 5))
        XCTAssertLessThan(compare.frame.maxX, app.buttons["editor.undo"].frame.minX, "compare sits left of Undo")
        compare.press(forDuration: 0.5)
        XCTAssertTrue(label(app).waitForExistence(timeout: 2), "Original label while holding compare")
    }
}

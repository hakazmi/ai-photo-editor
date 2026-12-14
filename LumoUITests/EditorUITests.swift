import XCTest

/// Filters tab → editor with the mock photo (`-mockPhoto` skips the picker).
final class EditorUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    private func launch(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-screen", "filters", "-mockPhoto", "-reduceMotion", "YES"] + extra
        app.launch()
        return app
    }

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id]
    }

    /// Opens the editor from the Filters tab and waits for the strip.
    @discardableResult
    private func openEditor(_ app: XCUIApplication, waitFor visibleItem: String = "filter.none") -> XCUIApplication {
        let choose = app.buttons["filters.choosePhoto"]
        XCTAssertTrue(choose.waitForExistence(timeout: 10), "Filters tab")
        choose.tap()
        XCTAssertTrue(element(app, visibleItem).waitForExistence(timeout: 10), "editor strip")
        return app
    }

    func testOpenEditorAndSaveIsEnabled() {
        let app = openEditor(launch())
        let save = app.buttons["editor.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        let enabled = NSPredicate(format: "isEnabled == true")
        expectation(for: enabled, evaluatedWith: save)
        waitForExpectations(timeout: 10)
        XCTAssertFalse(app.buttons["editor.undo"].isEnabled, "nothing to undo yet")
    }

    private func waitUntilSelected(_ app: XCUIApplication, _ id: String) {
        expectation(for: NSPredicate(format: "isSelected == true"), evaluatedWith: element(app, id))
        waitForExpectations(timeout: 5)
    }

    /// Selecting a filter marks it in the strip and shows the slider; no name pill over the photo. None hides the slider.
    func testSelectFilterShowsSliderNoneHidesIt() {
        let app = openEditor(launch())
        XCTAssertFalse(element(app, "editor.intensity").exists, "no slider for None")
        element(app, "filter.coast").tap()
        waitUntilSelected(app, "filter.coast")
        XCTAssertTrue(element(app, "editor.intensity").waitForExistence(timeout: 5))
        XCTAssertFalse(element(app, "editor.namePill").exists, "no filter name over the photo")

        element(app, "filter.none").tap()
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: element(app, "editor.intensity"))
        waitForExpectations(timeout: 5)
    }

    func testUndoReturnsToPreviousFilter() {
        let app = openEditor(launch())
        element(app, "filter.coast").tap()
        element(app, "filter.reel").tap()
        waitUntilSelected(app, "filter.reel")
        app.buttons["editor.undo"].tap()
        waitUntilSelected(app, "filter.coast")
        XCTAssertFalse(element(app, "filter.reel").isSelected)
        XCTAssertTrue(app.buttons["editor.redo"].isEnabled)
    }

    func testFavouritesShowOnlyFavouritedFilters() {
        let app = openEditor(launch(["-favourites", "mono"]))
        XCTAssertTrue(element(app, "filter.coast").exists)
        app.buttons["editor.favourites"].tap()
        XCTAssertTrue(element(app, "filter.mono").waitForExistence(timeout: 5), "favourited filter shown")
        XCTAssertFalse(element(app, "filter.coast").exists, "others hidden")
        app.buttons["editor.favourites"].tap()
        XCTAssertTrue(element(app, "filter.coast").waitForExistence(timeout: 5), "back to all filters")
    }

    func testSearchNarrowsTheStrip() {
        let app = openEditor(launch())
        XCTAssertTrue(element(app, "filter.reel").exists)
        app.buttons["editor.search"].tap()
        let field = app.textFields["editor.searchField"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.typeText("amal")
        XCTAssertTrue(element(app, "filter.coast").waitForExistence(timeout: 5))
        XCTAssertFalse(element(app, "filter.reel").exists)
        app.buttons["editor.searchCancel"].tap()
        XCTAssertTrue(element(app, "filter.reel").waitForExistence(timeout: 5), "cancel restores")
    }

    /// "Cinematic" is both a category tab and a filter name (id scope, in Travel): everything is found by id.
    func testCinematicCategoryAndFilterAreDistinct() {
        let app = openEditor(launch(["-category", "Pop"]), waitFor: "filter.bold")   // "Vivid"
        let tab = element(app, "category.Cinematic")
        XCTAssertTrue(tab.waitForExistence(timeout: 5), "Cinematic tab")
        tab.tap()
        XCTAssertTrue(element(app, "filter.moss").waitForExistence(timeout: 5), "Cinematic category's first filter")
        let hittable = NSPredicate(format: "isHittable == true")
        expectation(for: hittable, evaluatedWith: element(app, "filter.moss"))
        waitForExpectations(timeout: 5)

        app.buttons["editor.search"].tap()
        let field = app.textFields["editor.searchField"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.typeText("cinematic")
        XCTAssertTrue(element(app, "filter.scope").waitForExistence(timeout: 5), "the Cinematic filter")
        XCTAssertFalse(element(app, "filter.moss").exists, "category filters aren't search hits")
        element(app, "filter.scope").tap()
        waitUntilSelected(app, "filter.scope")
    }

    func testBackWithChangesAsksToDiscard() {
        let app = openEditor(launch())
        element(app, "filter.coast").tap()
        app.buttons["editor.back"].tap()
        XCTAssertTrue(element(app, "discard.title").waitForExistence(timeout: 5), "discard sheet")
        app.buttons["discard.keep"].tap()
        XCTAssertTrue(app.buttons["editor.save"].waitForExistence(timeout: 5), "still editing")

        app.buttons["editor.back"].tap()
        XCTAssertTrue(app.buttons["discard.discard"].waitForExistence(timeout: 5))
        app.buttons["discard.discard"].tap()
        XCTAssertTrue(app.buttons["filters.choosePhoto"].waitForExistence(timeout: 5), "back on the Filters tab")
    }

    func testBackWithoutChangesGoesStraightBack() {
        let app = openEditor(launch())
        app.buttons["editor.back"].tap()
        XCTAssertTrue(app.buttons["filters.choosePhoto"].waitForExistence(timeout: 5))
        XCTAssertFalse(element(app, "discard.title").exists)
    }
}

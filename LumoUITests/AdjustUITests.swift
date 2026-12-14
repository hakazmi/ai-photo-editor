import XCTest

/// Editor → Adjust tab: tool row, slider + value label, change dots, Reset all (one undo step), discard sheet.
final class AdjustUITests: XCTestCase {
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

    /// Opens the editor from the Filters tab and switches to Adjust.
    private func openAdjust(_ extra: [String] = []) -> XCUIApplication {
        let app = launch(extra)
        let choose = app.buttons["filters.choosePhoto"]
        XCTAssertTrue(choose.waitForExistence(timeout: 10), "Filters tab")
        choose.tap()
        XCTAssertTrue(element(app, "filter.none").waitForExistence(timeout: 10), "editor strip")
        app.buttons["Adjust"].firstMatch.tap()
        XCTAssertTrue(element(app, "editor.adjustTools").waitForExistence(timeout: 5), "adjust tool row")
        return app
    }

    private func wait(_ element: XCUIElement, _ format: String, timeout: TimeInterval = 5) {
        expectation(for: NSPredicate(format: format), evaluatedWith: element)
        waitForExpectations(timeout: timeout)
    }

    /// Drags the slider thumb from the centre to `fraction` of its width (0 = left end, 1 = right end).
    private func drag(_ slider: XCUIElement, to fraction: CGFloat) {
        let start = slider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let end = slider.coordinate(withNormalizedOffset: CGVector(dx: fraction, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: end)
    }

    func testAdjustTabSelectsGrainFirst() {
        let app = openAdjust()
        let grain = element(app, "adjust.grain")
        XCTAssertTrue(grain.exists)
        wait(grain, "isSelected == true")
        XCTAssertEqual(element(app, "editor.adjustTitle").label, "Grain")
        XCTAssertFalse(element(app, "adjust.resetAll").exists, "no Reset while nothing changed")
    }

    func testSelectToolShowsSliderAndValue() {
        let app = openAdjust()
        element(app, "adjust.exposure").tap()
        wait(element(app, "adjust.exposure"), "isSelected == true")
        XCTAssertTrue(element(app, "editor.adjustSlider").waitForExistence(timeout: 5))
        let value = element(app, "editor.adjustValue")
        XCTAssertTrue(value.waitForExistence(timeout: 5))
        XCTAssertEqual(value.label, "0")
        XCTAssertEqual(element(app, "editor.adjustTitle").label, "Exposure")
    }

    /// Changing a tool marks it (dot → value "…, changed"); Reset all clears every dot; Undo brings them back.
    func testChangedToolShowsDotResetAllClearsUndoRestores() {
        let app = openAdjust()
        element(app, "adjust.exposure").tap()
        drag(element(app, "editor.adjustSlider"), to: 0.85)
        let exposure = element(app, "adjust.exposure")
        wait(exposure, "value CONTAINS 'changed'")
        XCTAssertNotEqual(element(app, "editor.adjustValue").label, "0")

        element(app, "adjust.contrast").tap()
        drag(element(app, "editor.adjustSlider"), to: 0.2)
        let contrast = element(app, "adjust.contrast")
        wait(contrast, "value CONTAINS 'changed'")

        let reset = element(app, "adjust.resetAll")
        XCTAssertTrue(reset.waitForExistence(timeout: 5))
        reset.tap()
        wait(exposure, "value == '0'")
        wait(contrast, "value == '0'")
        wait(reset, "exists == false")

        app.buttons["editor.undo"].tap()   // Reset all is one step: both come back
        wait(exposure, "value CONTAINS 'changed'")
        wait(contrast, "value CONTAINS 'changed'")
    }

    func testAdjustmentOnlyEditAsksToDiscard() {
        let app = openAdjust()
        element(app, "adjust.grain").tap()
        drag(element(app, "editor.adjustSlider"), to: 0.6)
        wait(element(app, "adjust.grain"), "value CONTAINS 'changed'")
        app.buttons["editor.back"].tap()
        XCTAssertTrue(element(app, "discard.title").waitForExistence(timeout: 5), "discard sheet for adjustments only")
    }
}

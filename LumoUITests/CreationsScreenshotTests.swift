import XCTest

/// Writes Creations screenshots into `LUMO_SHOTS_DIR` (pass `TEST_RUNNER_LUMO_SHOTS_DIR=<abs path>`); skipped
/// otherwise. A review aid for states that need swipes or scrolling.
final class CreationsScreenshotTests: XCTestCase {
    private func save(_ app: XCUIApplication, _ name: String, dir: String) throws {
        let url = URL(fileURLWithPath: dir).appendingPathComponent("\(name).png")
        try XCUIScreen.main.screenshot().pngRepresentation.write(to: url)
    }

    func testWriteCreationsScreenshots() throws {
        guard let dir = ProcessInfo.processInfo.environment["LUMO_SHOTS_DIR"], !dir.isEmpty else {
            throw XCTSkip("set TEST_RUNNER_LUMO_SHOTS_DIR to write screenshots")
        }
        var app = XCUIApplication()
        app.launchArguments = ["-screen", "creations", "-seedCreations", "-reduceMotion", "YES"]
        app.launch()
        let ready = app.descendants(matching: .any).matching(identifier: "creation.ready").firstMatch
        XCTAssertTrue(ready.waitForExistence(timeout: 10))
        sleep(1)
        try save(app, "creations-seeded", dir: dir)

        app.swipeUp()
        sleep(1)
        try save(app, "creations-history", dir: dir)   // before-only, history-only and failed cards
        app.swipeDown()
        sleep(1)

        ready.swipeLeft()
        XCTAssertTrue(app.buttons["Delete"].waitForExistence(timeout: 5))
        sleep(1)
        try save(app, "creations-swipe-delete", dir: dir)
        app.buttons["Delete"].tap()
        XCTAssertTrue(app.buttons["Undo"].waitForExistence(timeout: 3))
        try save(app, "creations-undo-toast", dir: dir)

        app.terminate()
        app = XCUIApplication()
        app.launchArguments = ["-screen", "creations", "-seedCreations", "-clearSheet", "-reduceMotion", "YES"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["clear.title"].waitForExistence(timeout: 10))
        sleep(1)
        try save(app, "creations-clear-sheet", dir: dir)

        app.terminate()
        app = XCUIApplication()
        app.launchArguments = ["-screen", "creations", "-resetCreations", "-reduceMotion", "YES"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["creations.empty"].waitForExistence(timeout: 10))
        sleep(1)
        try save(app, "creations-empty", dir: dir)
    }
}

import XCTest

/// The reader's bars. They hide by themselves 3.5 s after they show, so nothing relies on them
/// without showing them first.
extension SmokeTestCase {
    func back(_ app: XCUIApplication) -> XCUIElement { app.buttons["reader:backButton"] }

    /// Shows the bars by a tap, so the next 3.5 s are theirs (bars already shown are hidden first:
    /// they might hide by themselves any moment).
    func showBars(_ app: XCUIApplication) {
        hideBars(app)
        tapText(app)
        XCTAssertTrue(back(app).isThere(within: 3), "a tap shows the bars")
    }

    func hideBars(_ app: XCUIApplication) {
        if !back(app).exists { return }
        tapText(app)
        // 5 s: should they have hidden by themselves just before the tap, it showed them for 3.5 s.
        XCTAssertTrue(waitForAbsence(back(app), timeout: 5), "a tap hides the bars")
    }

    func tapText(_ app: XCUIApplication) { center(app).tap() }

    func center(_ app: XCUIApplication) -> XCUICoordinate {
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    }
}

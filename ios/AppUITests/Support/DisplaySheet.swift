import XCTest

/// The reader's Display sheet.
extension ReaderSmokeTestCase {
    func closeSheet(_ app: XCUIApplication) {
        // Drag the sheet down by its title (from the large detent it may take two).
        let bottom = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 1))
        for _ in 0..<3 where app.buttons["theme_NIGHT"].exists {
            let title = app.staticTexts["Display"].firstMatch
            guard title.exists else { break }
            title.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.1, thenDragTo: bottom)
            _ = waitForAbsence(app.buttons["theme_NIGHT"], timeout: 2)
        }
        XCTAssertTrue(waitForAbsence(app.buttons["theme_NIGHT"], timeout: 5), "the sheet closed")
    }

    /// Scrolls the Display sheet by its own scroll view (never by a control, which scrolls away) until
    /// `control` is hittable and well clear of the screen's bottom edge. The first swipe may lift the
    /// sheet to its large detent; a swipe at the end of the content moves nothing.
    func scrollDisplaySheet(_ app: XCUIApplication, until control: XCUIElement) {
        let sheet = app.scrollViews.containing(.button, identifier: "theme_NIGHT").firstMatch
        XCTAssertTrue(sheet.isThere(within: 5), "the Display sheet's scroll view")
        let screen = app.windows.firstMatch.frame
        for _ in 0..<8 where !(control.exists && control.isHittable) || control.frame.maxY > screen.maxY - 120 {
            sheet.swipeUp(velocity: .slow)
        }
    }

    /// Sets the Display sheet's switch `id` (labelled `name`) on or off.
    func setSwitch(_ app: XCUIApplication, _ id: String, _ name: String, on: Bool) {
        showBars(app)
        app.buttons["reader:displaySettingsButton"].tap()
        let toggle = app.switches[id]
        XCTAssertTrue(app.buttons["theme_NIGHT"].isThere(within: 5))
        scrollDisplaySheet(app, until: toggle)
        XCTAssertTrue(toggle.isHittable)
        if (toggle.value as? String == "1") != on {
            // The switch sits at the row's trailing edge.
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        }
        let set = expectation(for: NSPredicate(format: "value == %@", on ? "1" : "0"), evaluatedWith: toggle)
        XCTAssertEqual(XCTWaiter().wait(for: [set], timeout: 3), .completed, "\(name) \(on ? "on" : "off")")
        closeSheet(app)
        _ = settledPosition(app)
    }
}

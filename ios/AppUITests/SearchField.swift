import XCTest

/// The screen's `.searchable` field. On the iPad in portrait the four-tab bar leaves the navigation
/// bar no room for the field, and the system shows it as a "Search" button that expands it: tapped
/// first when there is no field. On the iPad only: a field collapsed on an iPhone fails the test.
/// Shared by `CatalogSmokeUITests` and `ReaderSmokeUITests.testSavedWords`.
@MainActor
func searchField(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
    let field = app.searchFields.firstMatch
    let collapsed = app.navigationBars.buttons["Search"].firstMatch
    if UIDevice.current.userInterfaceIdiom == .pad, !field.waitForExistence(timeout: 3), collapsed.exists {
        collapsed.tap()
    }
    XCTAssertTrue(field.waitForExistence(timeout: 10), "the search field", file: file, line: line)
    return field
}

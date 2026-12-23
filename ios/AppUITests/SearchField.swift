import XCTest

/// The screen's `.searchable` field. Catalog, Library and Words show it always
/// (`.navigationBarDrawer(displayMode: .always)`): a field collapsed into a "Search" button, or
/// hidden until the list is pulled down, fails the test on the iPhone and the iPad alike.
/// Shared by `CatalogSmokeUITests` and `ReaderSmokeUITests.testSavedWords`.
@MainActor
func searchField(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
    let field = app.searchFields.firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 10), "the search field", file: file, line: line)
    return field
}

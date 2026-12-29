import XCTest

/// The translations in the reader's list, and the translator picker's rows.
extension ReaderSmokeTestCase {
    /// The rows on screen whose identifier starts with `prefix`, read in one snapshot: id → frame
    /// and label.
    func rowsOnScreen(_ app: XCUIApplication, _ prefix: String) -> [String: (frame: CGRect, label: String)] {
        guard let root = try? app.snapshot() else { return [:] }
        let window = app.windows.firstMatch.frame
        var rows: [String: (frame: CGRect, label: String)] = [:]
        func visit(_ node: any XCUIElementSnapshot) {
            if node.identifier.hasPrefix(prefix), node.frame.height > 0, node.frame.intersects(window) {
                rows[node.identifier] = (node.frame, node.label)
            }
            for child in node.children { visit(child) }
        }
        visit(root)
        return rows
    }

    /// The translations on screen still awaited.
    func awaitedOnScreen(_ app: XCUIApplication) -> [String] {
        rowsOnScreen(app, "translation_").filter { $0.value.label == awaited }.keys.sorted()
    }

    /// Opens the novel and waits for the translations on screen, then for the bars to hide.
    func openTranslated(_ app: XCUIApplication) {
        open(app, novel)
        _ = waitUntil(timeout: 240) { self.awaitedOnScreen(app).isEmpty && !self.rowsOnScreen(app, "translation_").isEmpty }
        _ = waitForAbsence(back(app), timeout: 6)
    }

    func translatorRow(_ app: XCUIApplication, _ name: String) -> XCUIElement {
        app.buttons["translator_row_\(name)"]
    }
}

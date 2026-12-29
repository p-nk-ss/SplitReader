import XCTest

/// The tab bar, Settings and the transient notice.
extension ReaderSmokeTestCase {
    /// The tab bar's buttons, left to right (a bar at the bottom on the iPhone, at the top on the iPad).
    func tabNames(_ app: XCUIApplication) -> [String] {
        let names: Set = ["Library", "Catalog", "Almanac", "Words", "Settings"]
        let bar = app.tabBars.firstMatch
        let buttons = (bar.exists ? bar.buttons : app.buttons).allElementsBoundByIndex
            .filter { names.contains($0.label) }
            .map { (label: $0.label, frame: $0.frame) }
        // The tabs share a line: a button of the same name elsewhere (a toolbar's Settings) does not.
        guard let library = buttons.first(where: { $0.label == "Library" }) else { return [] }
        let ordered = buttons.filter { abs($0.frame.midY - library.frame.midY) < 8 }
            .sorted { $0.frame.minX < $1.frame.minX }
            .map(\.label)
        // On the iPad each tab is reported twice, side by side in the order: one name each.
        return ordered.enumerated().filter { $0.offset == 0 || ordered[$0.offset - 1] != $0.element }.map(\.element)
    }

    func openWordsTab(_ app: XCUIApplication) {
        openTab(app, "Words", within: 10)
        XCTAssertTrue(element(app, "words_count").isThere(within: 10), "the Words tab opens")
    }

    func openSettings(_ app: XCUIApplication) {
        app.buttons["Settings"].firstMatch.tap()
        _ = app.navigationBars["Settings"].isThere(within: 5)
    }

    /// Scrolls Settings until `target` is on screen: down first, then back up.
    func scrollSettings(_ app: XCUIApplication, to target: XCUIElement) {
        let form = app.collectionViews.firstMatch
        let screen = app.windows.firstMatch.frame
        func visible() -> Bool {
            target.exists && target.isHittable && target.frame.maxY < screen.maxY - 100 && target.frame.minY > screen.minY + 80
        }
        for _ in 0..<10 where !visible() { form.swipeUp(velocity: .slow) }
        for _ in 0..<14 where !visible() { form.swipeDown(velocity: .slow) }
    }

    /// Whether the transient notice reads `text` within `timeout` (it shows for 2 s, or 4 s).
    /// Read from one snapshot: the notice can go between an `exists` and a `label` query.
    func noticeReads(_ app: XCUIApplication, _ text: String, within timeout: TimeInterval = 3) -> Bool {
        var shown = "-"
        let read = waitUntil(timeout: timeout, every: 0.1) {
            shown = self.snapshotElements(app) { $0 == "transient_notice" }["transient_notice"]?.label ?? "-"
            return shown == text
        }
        if !read { print("UITests.notice: read \"\(shown)\", not \"\(text)\"") }
        return read
    }
}

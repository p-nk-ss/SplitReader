import XCTest

/// What the journeys that open the reader share. It has no tests. The helpers are extensions of it,
/// in a file each by what they drive: `ReaderPlace`, `ReaderGestures`, `DisplaySheet`, `Translations`,
/// `WordBubble`, `TabsAndSettings`, `Elements`; the bars are in `ReaderBars`.
///
/// The place is read from `reader_position`, a Debug-only 1×1 element whose value is the reported
/// position "chapter:paragraph:offset". Paragraphs are `original_<c>_<p>`, mastheads
/// `masthead_<c>`. The bars hide 3.5 s after they show: nothing here relies on them without
/// showing them first (`showBars`).
///
/// Screenshots are attached to the result; with `TEST_RUNNER_MIRROLIT_SCREENSHOT_DIR=<folder>` they
/// are also written there as `reader-<name>-<iphone|ipad>-<appearance>.png` (see
/// `LibrarySmokeUITests`).
@MainActor
class ReaderSmokeTestCase: SmokeTestCase {
    let novel = "The River Crossing" // en-novel.epub
    /// en-novel.epub's paragraphs, chapter by chapter.
    static let novelChapterSizes = [42, 8, 60] + Array(repeating: 8, count: 19)
    let shortBook = "A Short Crossing" // short-novel.epub
    /// A paragraph's translation column while its translation is awaited (the shimmer's label).
    let awaited = "Translating"

    override var screenshotPrefix: String { "reader-" }

    func open(_ app: XCUIApplication, _ title: String, file: StaticString = #filePath, line: UInt = #line) {
        let card = card(app, title)
        XCTAssertTrue(card.isThere(within: 30), "no card for \(title)", file: file, line: line)
        // The card is in the tree under a reader being left, whose probe must not pass for the new one's.
        XCTAssertTrue(!probe(app).exists || waitForAbsence(probe(app), timeout: 5), "precondition: no reader is open",
                      file: file, line: line)
        card.tap()
        XCTAssertTrue(probe(app).isThere(within: 30), "\(title) opens", file: file, line: line)
    }

    /// Home, then (once the system reports the app in the background) the end of the process: what
    /// iOS does to a background app without notice. A kill before the app left the foreground would
    /// skip the flush on going to the background.
    func sendToBackgroundAndTerminate(_ app: XCUIApplication, homePressed: Bool = false) {
        if !homePressed { XCUIDevice.shared.press(.home) }
        let started = Date()
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) || app.state == .runningBackgroundSuspended,
                      "the app went to the background")
        print("UITests.background: \(Int(Date().timeIntervalSince(started) * 1000)) ms after Home")
        app.terminate()
    }
}

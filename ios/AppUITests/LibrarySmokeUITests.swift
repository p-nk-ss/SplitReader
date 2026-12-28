import XCTest

/// The Library end to end on a simulator (XCTest: UI tests cannot run under Swift Testing). Every
/// run starts from empty data (`-debugFreshData`) and imports the fixtures of `e2e/books` from the
/// host (`-debugImport`). Run on "iPhone 17" and "iPad Pro 11-inch (M5)".
///
/// Screenshots of the Library (and of the delete sheet and Settings) are attached to the result;
/// with `TEST_RUNNER_MIRROLIT_SCREENSHOT_DIR=<folder>` they are also written there as
/// `library-<iphone|ipad>-<appearance>.png`, the appearance named by
/// `TEST_RUNNER_MIRROLIT_APPEARANCE` (default `light`; the simulator's own setting decides what it
/// looks like: `xcrun simctl ui <device> appearance dark`).
@MainActor
final class LibrarySmokeUITests: XCTestCase {
    private let coverBook = "The Blue Cover Book" // cover-b.epub
    private let fb2Book = "The Complete Letters" // full-features.fb2
    private let mobiBook = "Plain MOBI Test" // plain.mobi
    private let fourthBook = "Tiny Book" // tiny.epub
    private let fifthBook = "A Short Crossing" // short-novel.epub

    override func setUp() {
        continueAfterFailure = false
    }

    func testLibrary() {
        // Three books, one of each format: three cards.
        var app = launch(["-debugFreshData", "-debugImport", books("cover-b.epub", "full-features.fb2", "plain.mobi")])
        assertCards(app, [coverBook, fb2Book, mobiBook])
        // One accessibility element per card: the title read once (not again for the cover).
        XCTAssertEqual(card(app, coverBook).label, "\(coverBook), by Test Author")
        screenshot(app, "library")

        // With the search field focused, one tap on a shelf tab selects it (on both devices).
        searchField(app).tap()
        let unread = app.segmentedControls.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Unread'")).firstMatch
        XCTAssertTrue(unread.isThere(within: 5), "the Unread tab")
        unread.tap()
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isSelected == true"), object: unread)
        XCTAssertEqual(
            XCTWaiter().wait(for: [selected], timeout: 5), .completed,
            "one tap on Unread while the search field is focused selects it"
        )

        // They survive a relaunch.
        app = launch([])
        assertCards(app, [coverBook, fb2Book, mobiBook])

        // A fourth on the free tier: "Library is full", nothing added.
        app = launch(["-debugImport", books("tiny.epub")])
        let full = app.alerts["Library is full"]
        XCTAssertTrue(full.isThere(within: 30), "the free tier holds three books")
        full.buttons["Got it"].tap()
        // A hold: the three cards are there under the alert already, and nothing on screen says that a
        // fourth, wrongly added, would have been listed by now.
        Thread.sleep(forTimeInterval: 1)
        assertCards(app, [coverBook, fb2Book, mobiBook], absent: [fourthBook])

        // Delete one, the reading-data toggle left off: two cards.
        card(app, fb2Book).press(forDuration: 1.2)
        let deleteItem = app.buttons["Delete book"]
        XCTAssertTrue(deleteItem.isThere(within: 5))
        deleteItem.tap()
        let toggle = app.switches["delete_book_also_data_checkbox"]
        XCTAssertTrue(toggle.isThere(within: 5))
        XCTAssertEqual(toggle.value as? String, "0", "the sheet opens with the toggle off")
        screenshot(app, "delete-sheet")
        app.buttons["Delete"].tap()
        // The other cards are there already: the delete shows by its own card going.
        let gone = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: card(app, fb2Book))
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 10), .completed, "the deleted book's card goes")
        assertCards(app, [coverBook, mobiBook], absent: [fb2Book])

        // Premium (debug) on in Settings: past the free limit.
        // A tab bar at the bottom on iPhone, a tab button at the top on iPad: any "Settings" button.
        app.buttons["Settings"].firstMatch.tap()
        let premium = app.switches["settings_debug_premium_switch"]
        // Below the Reading section: the form makes its rows only when they scroll into view.
        let screen = app.windows.firstMatch.frame
        for _ in 0..<8 where !premium.isHittable || premium.frame.maxY > screen.maxY - 100 {
            app.swipeUp()
        }
        XCTAssertTrue(premium.isThere(within: 5))
        XCTAssertEqual(premium.value as? String, "0", "fresh data: the free tier")
        // The switch itself sits at the row's trailing edge; a tap on the label does not toggle it.
        premium.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertTrue(app.staticTexts["Premium active · unlimited library"].isThere(within: 5))
        screenshot(app, "settings")

        app = launch(["-debugImport", books("tiny.epub", "short-novel.epub")])
        assertCards(app, [coverBook, mobiBook, fourthBook, fifthBook])
        XCTAssertFalse(app.alerts["Library is full"].exists)

        // A card opens the reader; its top bar shows the book's title. The bars hide 3.5 s after the
        // book shows: the query matches title and label in one step, and if the bars have gone a tap
        // on the page brings them back.
        card(app, fourthBook).tap()
        XCTAssertTrue(app.descendants(matching: .any)["reader_position"].isThere(within: 30), "the book opens")
        let title = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier == 'reader_title' AND label BEGINSWITH %@", fourthBook + " · ")).firstMatch
        let shown = title.isThere(within: 2)
        if !shown {
            app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            XCTAssertTrue(title.isThere(within: 5), "the reader's top bar shows the book's title")
        }
        screenshot(app, "reader")
    }

    // MARK: - Helpers

    private func launch(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.terminate()
        // The app translates an open book now: every pack comes from a folder that does not exist, so a
        // download fails at once on the device and no test reaches the network (ruling R8).
        app.launchArguments = arguments + ["-debugPacks", "/var/empty/mirrolit-ui-test-no-packs"]
        app.launch()
        return app
    }

    private func card(_ app: XCUIApplication, _ title: String) -> XCUIElement {
        app.buttons["book_card_\(title)"]
    }

    /// Waits for the cards of `titles` (imports run at start), then checks none of `absent` shows.
    private func assertCards(
        _ app: XCUIApplication, _ titles: [String], absent: [String] = [], file: StaticString = #filePath, line: UInt = #line
    ) {
        for title in titles {
            XCTAssertTrue(card(app, title).isThere(within: 60), "no card for \(title)", file: file, line: line)
        }
        // Loading has ended: no import is still running.
        let loading = app.descendants(matching: .any)["library_loading"]
        let ended = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: loading)
        wait(for: [ended], timeout: 60)
        for title in absent {
            XCTAssertFalse(card(app, title).exists, "\(title) must not be in the Library", file: file, line: line)
        }
        let shown = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'book_card_'")).count
        XCTAssertEqual(shown, titles.count, "cards in the Library", file: file, line: line)
    }

    /// The host paths of fixtures from `e2e/books`, comma-separated for `-debugImport`.
    private func books(_ names: String...) -> String {
        names.map { repoRoot.appendingPathComponent("e2e/books/\($0)").path }.joined(separator: ",")
    }

    private var repoRoot: URL {
        var url = URL(fileURLWithPath: #filePath)
        while url.path != "/" {
            url.deleteLastPathComponent()
            if FileManager.default.fileExists(atPath: url.appendingPathComponent("golden/README.md").path) { return url }
        }
        XCTFail("repository root not found above \(#filePath)")
        return url
    }

    /// Attaches a screenshot named `<name>-<iphone|ipad>-<appearance>` and, when asked, writes it to
    /// the screenshot folder.
    private func screenshot(_ app: XCUIApplication, _ name: String) {
        let environment = ProcessInfo.processInfo.environment
        let device = UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
        let fullName = "\(name)-\(device)-\(environment["MIRROLIT_APPEARANCE"] ?? "light")"
        let shot = app.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = fullName
        attachment.lifetime = .keepAlways
        add(attachment)
        if let folder = environment["MIRROLIT_SCREENSHOT_DIR"] {
            let file = URL(fileURLWithPath: folder).appendingPathComponent("\(fullName).png")
            XCTAssertNoThrow(try shot.pngRepresentation.write(to: file))
        }
    }
}

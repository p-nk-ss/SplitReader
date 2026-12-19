import XCTest

/// The Catalog end to end on a simulator, with no network: every launch passes `-debugCatalog`
/// with a folder of this test's own, whose `catalog.json` maps each request URL to a committed
/// fixture (the captured answers of `MirrolitCore`'s `Fixtures/catalog`, the Gutendex ones of
/// `app/src/test/resources/catalog`, and `e2e/books` for the EPUBs). The manifest is read at every
/// request, so a step rewrites it to change what "the network" answers. Run on "iPhone 17" and
/// "iPad Pro 11-inch (M5)".
///
/// A row is one accessibility element, the button `catalog_read_<listKey>`, labelled
/// "<title>, <author>"; its value is the languages line ("EN"), with ", Downloading" added during a
/// download.
@MainActor
final class CatalogSmokeUITests: XCTestCase {
    private let pride = "Pride and Prejudice"
    private let prideRow = "catalog_read_GUTENBERG/1342"
    private let aliceRow = "catalog_read_GUTENBERG/11"
    private let carol = "A Christmas Carol in Prose; Being a Ghost Story of Christmas"
    private let drood = "The Mystery of Edwin Drood"
    /// In `gutendex-popular.json`, not in the OPDS feed: the list came from the fallback.
    private let gutendexOnly = "Chambers's Twentieth Century Dictionary (part 1 of 4: A-D)"
    private let tinyTitle = "Tiny Book" // tiny.epub, keyed and titled by its content (ruling P-2)
    private let tinyFirstText = "A very short first line."
    private let unavailable = "This catalog is temporarily unavailable. Try again later."

    private let opdsPopular = "https://www.gutenberg.org/ebooks/search.opds/?sort_order=downloads"
    private let opdsDickens = "https://www.gutenberg.org/ebooks/search.opds/?query=dickens"
    private let prideEpub = "https://www.gutenberg.org/ebooks/1342.epub.images"
    private let aliceEpub = "https://www.gutenberg.org/ebooks/11.epub.images"
    private let sePopular = "https://standardebooks.org/ebooks"
    private let seDickens = "https://standardebooks.org/ebooks?query=dickens"
    private let gutendexPopular = "https://gutendex.com/books/?page=1"

    private var folder: URL!

    override func setUpWithError() throws {
        continueAfterFailure = false
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("mirrolit-catalog-smoke-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let folder = folder!
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
    }

    func testCatalog() throws {
        XCUIDevice.shared.orientation = .portrait
        addTeardownBlock { @MainActor in XCUIDevice.shared.orientation = .portrait }

        // 1. Fresh data: the Catalog's first search is the popular list.
        try writeManifest(working())
        var app = launch(["-debugFreshData"])
        openTab(app, "Catalog")
        XCTAssertTrue(app.staticTexts["POPULAR"].waitForExistence(timeout: 30), "1: the popular label")
        XCTAssertTrue(row(app, titled: pride).waitForExistence(timeout: 10), "1: Pride and Prejudice is listed")
        screenshot(app, "catalog")

        // 2. A search shows its results; clearing the field shows the popular list again.
        search(app, "dickens")
        XCTAssertTrue(app.staticTexts["RESULTS"].waitForExistence(timeout: 30), "2: the results label")
        XCTAssertTrue(row(app, titled: carol).waitForExistence(timeout: 10), "2: A Christmas Carol is listed")
        clearSearch(app, "dickens")
        XCTAssertTrue(app.staticTexts["POPULAR"].waitForExistence(timeout: 30), "2: popular again after clearing")
        XCTAssertTrue(row(app, titled: pride).waitForExistence(timeout: 10), "2: Pride and Prejudice again")

        // 3. Standard Ebooks (its "dickens" listing holds Edwin Drood); its rows carry "EN".
        pickSource(app, "Standard Ebooks")
        search(app, "dickens")
        let droodRow = row(app, titled: drood)
        XCTAssertTrue(droodRow.waitForExistence(timeout: 30), "3: Edwin Drood is listed")
        XCTAssertEqual(droodRow.value as? String, "EN", "3: its languages line")
        clearSearch(app, "dickens")
        XCTAssertTrue(app.staticTexts["POPULAR"].waitForExistence(timeout: 30), "3: the field is empty again")

        // 4. Back on Open Library, "Read" downloads the book (tiny.epub) and opens it at its first text.
        pickSource(app, "Open Library")
        let prideButton = app.buttons[prideRow]
        XCTAssertTrue(prideButton.waitForExistence(timeout: 30), "4: Pride and Prejudice is listed")
        prideButton.tap()
        assertReaderOpens(app, "4")
        leaveReader(app)
        // The list stays in the tree under a pushed reader: the reader must be gone and the tab bar
        // (hidden by the reader) back.
        XCTAssertTrue(waitForAbsence(app.descendants(matching: .any)["reader_position"], timeout: 10)
            && app.buttons["Library"].firstMatch.waitForExistence(timeout: 10)
            && app.buttons[prideRow].exists, "4: Back returns to the Catalog")
        openTab(app, "Library")
        XCTAssertTrue(card(app, tinyTitle).waitForExistence(timeout: 30), "4: the Library shows the book's card")
        openTab(app, "Catalog")

        // 5. Every URL offline: the remembered book still opens; another shows the banner, no Retry.
        try writeManifest(working().map { ["url": $0["url"]!, "error": "offline"] })
        XCTAssertTrue(app.buttons[prideRow].waitForExistence(timeout: 10))
        app.buttons[prideRow].tap()
        assertReaderOpens(app, "5")
        leaveReader(app)
        let alice = app.buttons[aliceRow]
        // Back on the Catalog: the same Back as step 4's, already asserted there.
        _ = alice.waitForExistence(timeout: 10)
        alice.tap()
        let banner = app.descendants(matching: .any)["catalog_error_banner"]
        XCTAssertTrue(banner.waitForExistence(timeout: 30), "5: the error banner")
        XCTAssertTrue(banner.staticTexts["No internet connection."].exists, "5: the offline message")
        XCTAssertFalse(banner.buttons["Retry"].exists, "5: a failed download has no Retry")
        screenshot(app, "catalog-banner")
        banner.buttons["Dismiss"].tap()
        XCTAssertTrue(waitForAbsence(banner, timeout: 5), "5: Dismiss removes the banner")

        // 6. gutenberg.org down, Gutendex up: the list comes from the fallback. Both down: the
        // centred message and Retry; once they answer again, Retry shows the list.
        try writeManifest([
            ["url": opdsPopular, "status": 503],
            ["url": gutendexPopular, "file": catalogFixture("gutendex-popular.json")],
        ])
        app = launch([])
        openTab(app, "Catalog")
        XCTAssertTrue(row(app, titled: gutendexOnly).waitForExistence(timeout: 30), "6: a title from gutendex-popular.json")
        try writeManifest([["url": opdsPopular, "status": 503], ["url": gutendexPopular, "status": 503]])
        app = launch([])
        openTab(app, "Catalog")
        XCTAssertTrue(app.staticTexts[unavailable].waitForExistence(timeout: 30), "6: the centred unavailable message")
        let retry = app.buttons["Retry"]
        XCTAssertTrue(retry.exists, "6: Retry under the message")
        try writeManifest(working())
        retry.tap()
        XCTAssertTrue(row(app, titled: gutendexOnly).waitForExistence(timeout: 30), "6: Retry shows the list")
        XCTAssertFalse(app.staticTexts[unavailable].exists, "6: the message is gone")

        // 7. Three books already: a new catalog book is refused before any download. Its EPUB is
        // offline, so a download asked before the limit check would end in the banner, not the alert.
        app = launch(["-debugFreshData", "-debugImport", books("cover-b.epub", "full-features.fb2", "plain.mobi")])
        let three = ["The Blue Cover Book", "The Complete Letters", "Plain MOBI Test"]
        assertCards(app, three, "7")
        openTab(app, "Catalog")
        let newBook = app.buttons[aliceRow]
        // The popular list of a fresh launch, already asserted in step 1.
        _ = newBook.waitForExistence(timeout: 30)
        try writeManifest(working().map { $0["url"] == aliceEpub ? ["url": aliceEpub, "error": "offline"] : $0 })
        newBook.tap()
        let full = app.alerts["Library is full"]
        XCTAssertTrue(full.waitForExistence(timeout: 30), "7: Library is full")
        XCTAssertFalse(app.descendants(matching: .any)["catalog_error_banner"].exists, "7: nothing was fetched")
        full.buttons["Got it"].tap()
        openTab(app, "Library")
        assertCards(app, three, "7")
    }

    // MARK: - The manifest

    /// Every listing and book of the journey, answered.
    private func working() -> [[String: String]] {
        [
            ["url": opdsPopular, "file": catalogFixture("opds-popular.xml")],
            ["url": opdsDickens, "file": catalogFixture("opds-dickens.xml")],
            ["url": sePopular, "file": catalogFixture("se-default.html")],
            ["url": seDickens, "file": catalogFixture("se-dickens.html")],
            ["url": gutendexPopular, "file": catalogFixture("gutendex-popular.json")],
            ["url": prideEpub, "file": book("tiny.epub")],
            ["url": aliceEpub, "file": book("short-novel.epub")],
        ]
    }

    private func writeManifest(_ entries: [[String: Any]]) throws {
        let data = try JSONSerialization.data(withJSONObject: entries)
        try data.write(to: folder.appendingPathComponent("catalog.json"), options: .atomic)
    }

    private func catalogFixture(_ name: String) -> String {
        let core = repoRoot.appendingPathComponent("ios/Packages/MirrolitCore/Tests/MirrolitCoreTests/Fixtures/catalog/\(name)")
        if FileManager.default.fileExists(atPath: core.path) { return core.path }
        return repoRoot.appendingPathComponent("app/src/test/resources/catalog/\(name)").path
    }

    private func book(_ name: String) -> String {
        repoRoot.appendingPathComponent("e2e/books/\(name)").path
    }

    // MARK: - Helpers

    private func launch(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.terminate()
        // No pack download reaches the network either (ruling R8 of 2B).
        app.launchArguments = arguments + [
            "-debugCatalog", folder.path, "-debugPacks", "/var/empty/mirrolit-ui-test-no-packs",
        ]
        app.launch()
        return app
    }

    /// A tab bar at the bottom on iPhone, tab buttons at the top on iPad: any button of that name.
    private func openTab(_ app: XCUIApplication, _ name: String) {
        let tab = app.buttons[name].firstMatch
        XCTAssertTrue(tab.waitForExistence(timeout: 30), "the \(name) tab")
        tab.tap()
    }

    /// The row whose label starts with "<title>, ".
    private func row(_ app: XCUIApplication, titled title: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'catalog_read_' AND label BEGINSWITH %@", title + ", ")).firstMatch
    }

    private func search(_ app: XCUIApplication, _ text: String) {
        let field = searchField(app)
        field.tap()
        field.typeText(text)
    }

    /// Deletes the typed text character by character: the field ends empty.
    private func clearSearch(_ app: XCUIApplication, _ typed: String) {
        let field = searchField(app)
        // A tap on a focused field could move the caret away from the end.
        if (field.value(forKey: "hasKeyboardFocus") as? Bool) != true { field.tap() }
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: typed.count))
    }

    private func pickSource(_ app: XCUIApplication, _ name: String) {
        let segment = app.segmentedControls["catalog_source_picker"].buttons[name]
        XCTAssertTrue(segment.waitForExistence(timeout: 10), "the \(name) segment")
        let searching = (app.searchFields.firstMatch.value(forKey: "hasKeyboardFocus") as? Bool) == true
        segment.tap()
        // On the iPad a tap outside the active search field (the always-shown drawer field) only
        // ends the search — the title and the tab bar come back — and selects nothing (seen in the
        // simulator, iOS 26.5). A user taps the segment again; so does the test.
        if UIDevice.current.userInterfaceIdiom == .pad, searching, !segment.isSelected {
            segment.tap()
        }
        XCTAssertTrue(segment.isSelected, "the \(name) segment is selected")
    }

    /// The reader shows the downloaded book (tiny.epub) from its first text.
    private func assertReaderOpens(_ app: XCUIApplication, _ step: String) {
        XCTAssertTrue(app.descendants(matching: .any)["reader_position"].waitForExistence(timeout: 30), "\(step): the reader opens")
        let first = app.descendants(matching: .any)["original_0_0"]
        XCTAssertTrue(first.waitForExistence(timeout: 10), "\(step): the first paragraph")
        XCTAssertEqual(first.label, tinyFirstText, "\(step): the book's first text")
    }

    /// Back from the reader. The bars hide by themselves 3.5 s after they show, so (as the reader
    /// smoke test does) bars still shown are hidden first, and a tap then shows them for 3.5 s.
    private func leaveReader(_ app: XCUIApplication) {
        let back = app.buttons["reader:backButton"]
        let page = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        if back.exists {
            page.tap()
            XCTAssertTrue(waitForAbsence(back, timeout: 5), "a tap hides the bars")
        }
        page.tap()
        XCTAssertTrue(back.waitForExistence(timeout: 3), "a tap shows the reader's Back")
        back.tap()
    }

    private func card(_ app: XCUIApplication, _ title: String) -> XCUIElement {
        app.buttons["book_card_\(title)"]
    }

    /// Exactly these cards, once the imports have ended.
    private func assertCards(_ app: XCUIApplication, _ titles: [String], _ step: String) {
        for title in titles {
            XCTAssertTrue(card(app, title).waitForExistence(timeout: 60), "\(step): no card for \(title)")
        }
        XCTAssertTrue(waitForAbsence(app.descendants(matching: .any)["library_loading"], timeout: 60), "\(step): imports ended")
        let shown = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'book_card_'")).count
        XCTAssertEqual(shown, titles.count, "\(step): cards in the Library")
    }

    private func waitForAbsence(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        let gone = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: element)
        return XCTWaiter().wait(for: [gone], timeout: timeout) == .completed
    }

    /// The host paths of fixtures from `e2e/books`, comma-separated for `-debugImport`.
    private func books(_ names: String...) -> String {
        names.map(book).joined(separator: ",")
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

    /// Attaches a screenshot named `<name>-<iphone|ipad>-light` and, when asked, writes it to the
    /// screenshot folder (as `LibrarySmokeUITests` does).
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

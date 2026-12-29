import XCTest

/// A catalog book that is ready while another tab shows: said in a notice, never opened under that tab.
/// No network: `-debugCatalog` with a folder of this test's own (the captured popular list; the book is
/// `en-novel.epub`, answered after `downloadSeconds`).
@MainActor
final class HiddenDownloadSmokeUITests: ReaderSmokeTestCase {
    private let row = "catalog_read_GUTENBERG/1342"
    /// Time enough to be on another tab before the download ends (step 1 checks that it was).
    private static let downloadSeconds = 8.0

    /// Every session starts 600 s early (`-debugSessionHeadStart`), so a reader shown to nobody would
    /// leave at least 10 minutes in the Almanac.
    func testDownloadEndsUnderAnotherTab() throws {
        keepPortrait()
        let folder = try catalogFolder()
        let app = launch(["-debugFreshData", "-debugCatalog", folder.path, "-debugSessionHeadStart", "600"])
        openTab(app, "Catalog")
        let read = app.buttons[row]
        XCTAssertTrue(read.isThere(within: 30), "precondition: the popular list")

        // 1. Read, then Settings while the book downloads.
        read.tap()
        XCTAssertTrue(waitUntil(timeout: 3) { (read.value as? String ?? "").hasSuffix("Downloading") },
                      "precondition: the download runs")
        openTab(app, "Settings")
        XCTAssertTrue(app.navigationBars["Settings"].isThere(within: 5), "precondition: Settings shows")
        XCTAssertFalse(element(app, "transient_notice").exists, "precondition: the download has not ended yet")

        // 2. It ends: the notice (the catalog's title), Settings and its tab bar stay.
        XCTAssertTrue(noticeReads(app, "“Pride and Prejudice” is in your library", within: 30), "the notice")
        screenshot(app, "hidden-download-notice")
        XCTAssertTrue(waitForAbsence(element(app, "transient_notice"), timeout: 10), "the notice goes by itself")
        // Seconds after a reader would have been pushed (it took the tab bar away at once).
        XCTAssertTrue(app.navigationBars["Settings"].exists, "Settings still shows")
        XCTAssertEqual(tabNames(app), ["Library", "Catalog", "Almanac", "Words", "Settings"], "the tab bar stays")

        // 3. The Catalog shows its list, not a reader, and opens nothing late.
        openTab(app, "Catalog")
        XCTAssertTrue(waitUntil(timeout: 10) { read.exists && read.isHittable }, "the Catalog's list")
        XCTAssertFalse((read.value as? String ?? "").contains("Downloading"), "the row is idle again")
        XCTAssertFalse(probe(app).exists, "no reader in the Catalog")
        XCTAssertTrue(app.buttons["Library"].firstMatch.isHittable, "the tab bar in the Catalog")

        // 4. Nobody has read: no session was stored.
        openTab(app, "Almanac")
        XCTAssertTrue(element(app, "almanac_empty_title").isThere(within: 10), "the Almanac is empty")
        openTab(app, "Library")
        XCTAssertTrue(card(app, novel).isThere(within: 10), "the book is in the Library")
        let streak = element(app, "library_streak")
        XCTAssertTrue(streak.isThere(within: 10), "the Library's summary")
        XCTAssertEqual(streak.value as? String, "0/180m", "no reading time")

        // 5. It opens from its start; Back brings the tab bar back.
        open(app, novel)
        XCTAssertEqual(position(app), Place(0, 0, 0), "a new book opens at its start")
        showBars(app)
        back(app).tap()
        XCTAssertTrue(waitForAbsence(probe(app), timeout: 10), "the reader leaves")
        XCTAssertTrue(waitUntil(timeout: 10) { self.tabNames(app).count == 5 }, "the tab bar is back")
    }

    /// A temp folder (removed with the test) whose `catalog.json` answers the popular list and the book.
    private func catalogFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("mirrolit-hidden-download-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let popular = repoRoot.appendingPathComponent(
            "ios/Packages/MirrolitCore/Tests/MirrolitCoreTests/Fixtures/catalog/opds-popular.xml")
        let entries: [[String: Any]] = [
            ["url": "https://www.gutenberg.org/ebooks/search.opds/?sort_order=downloads", "file": popular.path],
            ["url": "https://www.gutenberg.org/ebooks/1342.epub.images", "file": book("en-novel.epub"),
             "delaySeconds": Self.downloadSeconds],
        ]
        try JSONSerialization.data(withJSONObject: entries)
            .write(to: folder.appendingPathComponent("catalog.json"), options: .atomic)
        return folder
    }
}

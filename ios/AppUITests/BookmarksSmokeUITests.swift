import XCTest

/// The reader's bookmarks: the journey of `testBookmarks`.
@MainActor
final class BookmarksSmokeUITests: ReaderSmokeTestCase {
    /// short-novel.epub's last paragraph (one chapter of 30).
    private let shortBookLastParagraph = 29

    /// Bookmarks (Plan 4A): the top bar's button and its sheet — add, the list, a jump, remove, a
    /// relaunch, a bookmark on a book's last screen. No packs: translation plays no part here.
    func testBookmarks() {
        keepPortrait()
        var app = launch(["-debugFreshData", "-debugImport", books("en-novel.epub", "short-novel.epub")])
        waitForCards(app, [novel, shortBook])
        let toggle = app.buttons["bookmarks_toggle"]
        let empty = element(app, "bookmarks_empty")
        let firstRow = app.buttons["bookmark_row_0_0"]

        // 1. A book never read: (0,0,0), not bookmarked; the sheet offers to bookmark and lists none.
        open(app, novel)
        XCTAssertEqual(settledPosition(app), Place(0, 0, 0), "a book never read opens at its start")
        let first = element(app, "original_0_0")
        XCTAssertTrue(first.isThere(within: 5), "the first paragraph")
        let firstText = first.label
        showBars(app)
        XCTAssertNotEqual(bookmarkValue(app), "Bookmarked", "nothing is bookmarked yet")
        openBookmarks(app)
        XCTAssertEqual(toggle.label, "Bookmark this page")
        XCTAssertTrue(empty.isThere(within: 5), "no bookmarks yet")

        // 2. The toggle adds (0,0) and the sheet stays; the row's caption and preview.
        toggle.tap()
        XCTAssertTrue(waitForLabel(toggle, "Remove bookmark here"), "the toggle now removes: \(toggleLabel(app))")
        XCTAssertTrue(firstRow.isThere(within: 5), "the bookmark is listed")
        XCTAssertTrue(toggle.exists, "the sheet stays open")
        XCTAssertFalse(empty.exists, "no empty text with a bookmark")
        XCTAssertEqual(firstRow.label, "Chapter 1 — The Ferry · ¶ 1")
        let preview = String(decoding: Array(firstText.utf16.prefix(80)), as: UTF16.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(firstRow.value as? String, preview, "the preview: the paragraph's first 80 characters, trimmed")

        // 3. Closed again: the bars still show, and the button is filled.
        closeBookmarks(app)
        XCTAssertTrue(back(app).exists, "the bars still show when the sheet closes")
        XCTAssertEqual(bookmarkValue(app), "Bookmarked", "the paragraph on top is bookmarked")

        // 4. A second bookmark in chapter 3, listed below the first.
        showBars(app)
        app.buttons["reader:chaptersButton"].tap()
        let row3 = app.buttons["reader:chapterRow:2"]
        XCTAssertTrue(row3.isThere(within: 5))
        row3.tap()
        XCTAssertEqual(settledPosition(app), Place(2, 0, 0))
        for _ in 0..<4 { app.swipeUp() }
        let p = settledPosition(app)
        XCTAssertEqual(p.chapter, 2, "four swipes stay in chapter 3: \(p)")
        let pRow = app.buttons["bookmark_row_2_\(p.paragraph)"]
        openBookmarks(app)
        XCTAssertEqual(toggle.label, "Bookmark this page", "\(p) is not bookmarked yet")
        toggle.tap()
        XCTAssertTrue(pRow.isThere(within: 5), "the bookmark at \(p) is listed")
        XCTAssertEqual(pRow.label, "Chapter 3 — The Long Crossing · ¶ \(p.paragraph + 1)")
        XCTAssertTrue(firstRow.exists, "the first bookmark is still listed")
        XCTAssertGreaterThan(pRow.frame.minY, firstRow.frame.minY, "ordered by chapter: chapter 3's below chapter 1's")
        screenshot(app, "bookmarks")

        // 5. A rotation there and back with the sheet open keeps its rows and the toggle's state.
        rotate(app, to: .landscapeLeft, settling: toggle)
        XCTAssertTrue(toggle.isThere(within: 5), "the sheet is open in landscape")
        XCTAssertTrue(waitForLabel(toggle, "Remove bookmark here"), "landscape: \(toggleLabel(app))")
        rotate(app, to: .portrait, settling: toggle)
        XCTAssertTrue(toggle.isThere(within: 5), "the sheet is open in portrait again")
        XCTAssertTrue(firstRow.isThere(within: 5) && pRow.isThere(within: 5), "both rows are still listed")
        XCTAssertTrue(waitForLabel(toggle, "Remove bookmark here"), "portrait again: \(toggleLabel(app))")
        closeBookmarks(app)
        _ = settledPosition(app)

        // 6. Elsewhere (chapter 2's start), a tap on the chapter-3 bookmark jumps there and closes the
        // sheet; the paragraph is on top and the button shows it bookmarked.
        showBars(app)
        app.buttons["reader:chaptersButton"].tap()
        let row2 = app.buttons["reader:chapterRow:1"]
        XCTAssertTrue(row2.isThere(within: 5))
        row2.tap()
        XCTAssertEqual(settledPosition(app), Place(1, 0, 0))
        openBookmarks(app)
        XCTAssertEqual(toggle.label, "Bookmark this page", "chapter 2's start is not bookmarked")
        XCTAssertTrue(pRow.isThere(within: 5))
        pRow.tap()
        XCTAssertTrue(waitForAbsence(toggle, timeout: 5), "a tap on a bookmark closes the sheet")
        let jumped = settledPosition(app)
        XCTAssertEqual(jumped, Place(2, p.paragraph, 0), "the bookmark's paragraph, from its top")
        assertOnTop(app, jumped, "after the bookmark jump")
        showBars(app)
        XCTAssertEqual(bookmarkValue(app), "Bookmarked", "the paragraph jumped to is bookmarked")

        // 7. A word bubble open with the bars shown; the Bookmarks button closes the selection. The ×
        // removes the first bookmark only, and the sheet stays. Closed: no bubble, the bars still show.
        let popup = element(app, "reader_word_popup")
        let bubbleTarget = paragraphToPress(app)
        showBars(app)
        pressOn(app, bubbleTarget)
        XCTAssertTrue(popup.isThere(within: 3), "a long press on \(bubbleTarget.id) opens the bubble")
        XCTAssertTrue(back(app).exists, "the bars still show with the bubble")
        openBookmarks(app, showingBars: false)
        app.buttons["bookmark_remove_0_0"].tap()
        XCTAssertTrue(waitForAbsence(firstRow, timeout: 5), "the × removes its bookmark")
        XCTAssertTrue(pRow.exists, "… and only that one")
        XCTAssertTrue(toggle.exists, "the sheet stays open")
        closeBookmarks(app)
        XCTAssertFalse(popup.exists, "opening the sheet closed the bubble")
        XCTAssertFalse(element(app, "selection_handle_start").exists, "… and the selection")
        // Back onto the bookmark (finding a paragraph to press may have dragged the text).
        openBookmarks(app)
        pRow.tap()
        XCTAssertTrue(waitForAbsence(toggle, timeout: 5), "a tap on a bookmark closes the sheet")
        XCTAssertEqual(settledPosition(app), Place(2, p.paragraph, 0), "on the bookmark again")

        // 8. Kept across a relaunch: on the bookmarked paragraph the button is filled before the sheet
        // ever opens; the sheet then lists exactly the one bookmark left.
        sendToBackgroundAndTerminate(app)
        app = launch([])
        waitForCards(app, [novel, shortBook])
        open(app, novel)
        let reopened = settledPosition(app)
        XCTAssertTrue(reopened.sameParagraph(Place(2, p.paragraph, 0)), "relaunch: \(reopened)")
        showBars(app)
        XCTAssertTrue(waitUntil(timeout: 2) { self.bookmarkValue(app) == "Bookmarked" },
                      "after a relaunch the button shows the bookmark before the sheet opens: \(bookmarkValue(app))")
        openBookmarks(app)
        XCTAssertTrue(pRow.isThere(within: 5), "the bookmark is kept")
        let listed = snapshotElements(app) { $0.hasPrefix("bookmark_row_") }.keys.sorted()
        XCTAssertEqual(listed, ["bookmark_row_2_\(p.paragraph)"], "exactly the one bookmark left")
        XCTAssertEqual(toggle.label, "Remove bookmark here")
        // A swipe on the row offers Delete, which does what its × does: on the iPhone the swipe stops
        // at the button, on the iPad it goes all the way and deletes by itself (as in Words). The
        // button is looked for in the list only.
        let swipeDelete = app.collectionViews.buttons["Delete"].firstMatch
        pRow.swipeLeft()
        // The sheet stays open: a swipe taken for a tap on the row would jump and close it.
        XCTAssertTrue(waitUntil(timeout: 5) { swipeDelete.exists || (!pRow.exists && toggle.exists) },
                      "a swipe on the row shows Delete (or, on the iPad, deletes) and leaves the sheet open")
        if pRow.exists { swipeDelete.tap() }
        XCTAssertTrue(waitForAbsence(pRow, timeout: 5), "the swipe's Delete removes the bookmark")
        XCTAssertTrue(toggle.exists, "the sheet stays open")
        XCTAssertTrue(empty.isThere(within: 5), "no bookmark left")
        closeBookmarks(app)

        // 9. A bookmark made on the short book's last screen: the jump lands on the same paragraph on
        // top, from its top, with the book's last paragraph on screen, bookmarked (J-RDR-04 step 8a).
        showBars(app)
        back(app).tap()
        open(app, shortBook)
        var end = position(app)
        for _ in 0..<60 {
            app.swipeUp(velocity: .fast)
            let now = settledPosition(app)
            if now == end { break }
            end = now
        }
        let q = settledPosition(app)
        showBars(app)
        XCTAssertEqual(element(app, "footer_percent").label, "100%", "the end of the book")
        // The book's last paragraph: the highest one laid out at the end.
        let lastParagraph = snapshotElements(app) { $0.hasPrefix("original_0_") }.keys
            .compactMap { Int($0.dropFirst("original_0_".count)) }.max() ?? -1
        XCTAssertEqual(lastParagraph, shortBookLastParagraph, "short-novel.epub's last paragraph is laid out at the end")
        let qRow = app.buttons["bookmark_row_0_\(q.paragraph)"]
        openBookmarks(app)
        toggle.tap()
        XCTAssertTrue(qRow.isThere(within: 5), "the bookmark at \(q) is listed")
        closeBookmarks(app)
        showBars(app)
        app.buttons["reader:chaptersButton"].tap()
        let row1 = app.buttons["reader:chapterRow:0"]
        XCTAssertTrue(row1.isThere(within: 5))
        row1.tap()
        XCTAssertEqual(settledPosition(app), Place(0, 0, 0))
        openBookmarks(app)
        XCTAssertTrue(qRow.isThere(within: 5))
        qRow.tap()
        XCTAssertTrue(waitForAbsence(toggle, timeout: 5), "a tap on a bookmark closes the sheet")
        let atEnd = settledPosition(app)
        XCTAssertEqual(atEnd, Place(0, q.paragraph, 0), "the last-screen bookmark lands on its paragraph, from its top: made at \(q)")
        assertOnTop(app, atEnd, "after the last-screen bookmark jump")
        // The last screen again (J-RDR-04 8a): the book's last paragraph shows, its start does not. Not
        // necessarily 100 %: the paragraph lands from its top, which is above the place it was made at
        // by that place's offset, so the end state comes back only when that offset is small (it
        // was on the iPhone, 44 pt; on the iPad, 78 pt, the last paragraph's end stayed below).
        XCTAssertTrue(onScreen(app, element(app, "original_0_\(lastParagraph)")), "the book's last paragraph (\(lastParagraph)) shows")
        XCTAssertFalse(onScreen(app, element(app, "original_0_0")), "the book's start does not")
        showBars(app)
        XCTAssertEqual(bookmarkValue(app), "Bookmarked", "the paragraph on top is the bookmarked one")

        // 10. Its × leaves the book with no bookmarks.
        openBookmarks(app)
        app.buttons["bookmark_remove_0_\(q.paragraph)"].tap()
        XCTAssertTrue(empty.isThere(within: 5), "no bookmarks again")
        XCTAssertFalse(qRow.exists)
        closeBookmarks(app)
    }

    // MARK: - Helpers

    /// The top bar's Bookmarks button's accessibility value (the bars shown): "Bookmarked" or "".
    private func bookmarkValue(_ app: XCUIApplication) -> String {
        // From one snapshot: the bars may hide between an `exists` and a `value` (a query that fails).
        let button = snapshotElements(app) { $0 == "reader:bookmarksButton" }["reader:bookmarksButton"]
        return button?.value ?? "(no button: the bars are hidden)"
    }

    /// The sheet's toggle's label now, for a failure message (from one snapshot: a query of a toggle
    /// that is gone would end the test).
    private func toggleLabel(_ app: XCUIApplication) -> String {
        snapshotElements(app) { $0 == "bookmarks_toggle" }["bookmarks_toggle"]?.label ?? "(no sheet)"
    }

    /// The top bar's Bookmarks opens the sheet (the bars shown first, unless they already are and
    /// must not be touched: a tap on the list would close a word bubble).
    private func openBookmarks(_ app: XCUIApplication, showingBars: Bool = true) {
        if showingBars { showBars(app) }
        app.buttons["reader:bookmarksButton"].tap()
        XCTAssertTrue(app.buttons["bookmarks_toggle"].isThere(within: 5), "the Bookmarks sheet")
    }

    /// Drags the Bookmarks sheet down by its title until it closes.
    private func closeBookmarks(_ app: XCUIApplication) {
        let toggle = app.buttons["bookmarks_toggle"]
        let bottom = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 1))
        for _ in 0..<3 where toggle.exists {
            let title = app.staticTexts["Bookmarks"].firstMatch
            guard title.exists else { break }
            title.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.1, thenDragTo: bottom)
            _ = waitForAbsence(toggle, timeout: 2)
        }
        XCTAssertTrue(waitForAbsence(toggle, timeout: 5), "the Bookmarks sheet closed")
    }

    /// A paragraph of the original whose first line is in the upper middle of the screen, long
    /// enough to have words on it (no translation needed: the bubble opens on the press).
    private func paragraphToPress(_ app: XCUIApplication) -> (id: String, text: String, frame: CGRect) {
        let height = app.windows.firstMatch.frame.height
        for attempt in 0..<6 {
            if attempt > 0 { dragText(app, by: -height * 0.15, hold: true) }
            let rows = snapshotElements(app) { $0.hasPrefix("original_") }
            let candidates = rows.filter { _, row in
                row.label.utf16.count > 40 && row.frame.minY > height * 0.25 && row.frame.minY < height * 0.5
            }
            if let found = candidates.min(by: { $0.value.frame.minY < $1.value.frame.minY }) {
                return (found.key, found.value.label, found.value.frame)
            }
        }
        XCTFail("no paragraph with its first line in the upper middle of the screen")
        return ("", "", .zero)
    }
}

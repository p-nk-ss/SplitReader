import XCTest

/// A word selected in the reader and its bubble: the journey of `testWordPopup`.
@MainActor
final class WordPopupSmokeUITests: ReaderSmokeTestCase {
    /// The word popup (Plan 2D) on `en-novel.epub`, translated en→de by the real Offline HQ pack
    /// (`TEST_RUNNER_BERGAMOT_PACKS`, as `testTranslation`; skipped without it), with
    /// `-debugTranslators` for Quick Translate's canned "[QUICK_TRANSLATE] <text>". A long press of
    /// 0.8 s on the first line of a paragraph of the original (clearly over the list's 0.5 s) selects a
    /// word; the bubble is `reader_word_popup` (`word_popup_header`, `_text`, `_body`, `_close`), the
    /// selection's ends `selection_handle_start` / `_end`. Every press waits for that paragraph's own
    /// translation: a press while the pack installs can show the pack-missing text instead.
    func testWordPopup() throws {
        let packs = try enDePacks()
        keepPortrait()
        let app = launch(
            ["-debugFreshData", "-debugImport", books("en-novel.epub"), "-debugTarget", "de", "-debugTranslators"],
            packs: packs)
        waitForCards(app, [novel])
        openTranslated(app)
        let popup = element(app, "reader_word_popup")
        let header = element(app, "word_popup_header")
        let selected = element(app, "word_popup_text")
        let close = element(app, "word_popup_close")
        let startHandle = element(app, "selection_handle_start")
        let endHandle = element(app, "selection_handle_end")

        // A quick drag on the original's text (a 0.2 s press, then 300 pt/s) scrolls and opens nothing.
        let atOpen = settledPosition(app)
        dragText(app, by: -200, hold: true, x: 0.25)
        XCTAssertGreaterThan(settledPosition(app), atOpen, "a quick drag on the text scrolls")
        XCTAssertFalse(popup.exists, "… and opens no bubble")

        // 1. Bars hidden. A 0.8 s press on a word: the bubble, "WORD", a word of the paragraph, both
        // handles, then the word's translation; the place and the text do not move.
        let target = wordTarget(app)
        let placeBefore = settledPosition(app)
        let frameBefore = element(app, target.id).frame
        let word = pressWord(app, target)
        XCTAssertEqual(header.label, "WORD")
        XCTAssertFalse(word.isEmpty, "a word is selected")
        XCTAssertTrue(target.text.contains(word), "the selected \"\(word)\" is a part of \(target.id)")
        XCTAssertTrue(startHandle.exists && endHandle.exists, "both handles show while a word is selected")
        let wordTranslation = bubbleTranslation(app)
        print("UITests.wordPopup: \(target.id) \"\(word)\" → \"\(wordTranslation)\"")
        XCTAssertEqual(settledPosition(app), placeBefore, "the popup leaves the place")
        XCTAssertEqual(element(app, target.id).frame.minY, frameBefore.minY, accuracy: 1, "… and the text where it was")
        screenshot(app, "word-popup")

        // A long press and a tap on the bubble's text: the bubble stays as it was, the bars stay hidden
        // (the touches never reach the list behind the card).
        selected.press(forDuration: 0.8)
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertTrue(popup.exists && header.label == "WORD" && selected.label == word,
                      "a long press on the bubble changes nothing: \(popup.exists) \(header.label) \(selected.label)")
        selected.tap()
        Thread.sleep(forTimeInterval: 1)
        XCTAssertTrue(popup.exists, "a tap on the bubble keeps it")
        XCTAssertFalse(back(app).exists, "the touches on the bubble leave the bars hidden")
        // Close: the bubble and the handles go, the bars stay hidden.
        close.tap()
        XCTAssertTrue(waitForAbsence(popup, timeout: 3), "Close closes the bubble")
        XCTAssertFalse(startHandle.exists || endHandle.exists, "… and the selection")
        Thread.sleep(forTimeInterval: 1)
        XCTAssertFalse(back(app).exists, "Close leaves the bars hidden")

        // 2. Bars hidden: a tap on the list closes the bubble and leaves the bars; the next tap shows them.
        pressWord(app, wordTarget(app))
        tapList(app)
        XCTAssertTrue(waitForAbsence(popup, timeout: 3), "a tap on the list closes the bubble")
        Thread.sleep(forTimeInterval: 1)
        XCTAssertFalse(back(app).exists, "… without showing the bars")
        tapList(app)
        XCTAssertTrue(back(app).isThere(within: 2), "the next tap shows the bars")

        // Bars shown: a long press on the footer where a line of the original lies under it selects
        // nothing (the list's text under the footer is not reached).
        chromePointOverText(app, "footer_percent")?.press(forDuration: 0.8)
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertFalse(popup.exists, "a long press on the footer opens no bubble: \(selected.exists ? selected.label : "")")
        // … nor one on the top bar's title over the text under it; and a tap on the footer leaves the
        // bars shown (as on the iPhone, where the list never sees it).
        // The book's start has its masthead under the top bar: slow drags bring a paragraph there.
        for _ in 0..<5 {
            showBars(app)
            if chromePointOverText(app, "reader_title", required: false) != nil { break }
            dragText(app, by: -50, hold: true)
        }
        showBars(app)
        chromePointOverText(app, "reader_title")?.press(forDuration: 0.8)
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertFalse(popup.exists, "a long press on the top bar opens no bubble: \(selected.exists ? selected.label : "")")
        showBars(app)
        chromePointOverText(app, "footer_percent")?.tap()
        Thread.sleep(forTimeInterval: 1)
        XCTAssertTrue(back(app).exists, "a tap on the footer leaves the bars shown")
        // A drag that starts on the top bar does not scroll the list under it (the list can scroll back
        // here: the drags above brought a paragraph under the top bar). (Not from the footer: on
        // the iPad it lies within the Dock's swipe-up area at the screen's bottom edge, and a drag up
        // from there was taken by the system.)
        let beforeChromeDrag = settledPosition(app)
        showBars(app)
        if let start = chromePointOverText(app, "reader_title") {
            start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 200)),
                        withVelocity: XCUIGestureVelocity(rawValue: 300), thenHoldForDuration: 0.3)
        }
        XCTAssertEqual(settledPosition(app), beforeChromeDrag, "a drag that starts on the top bar does not scroll the list")

        // Bars shown: a tap on the bubble's text and Close leave them.
        showBars(app)
        pressWord(app, wordTarget(app))
        selected.tap()
        Thread.sleep(forTimeInterval: 1)
        XCTAssertTrue(popup.exists, "a tap on the bubble keeps it (bars shown)")
        XCTAssertTrue(back(app).exists, "… and leaves the bars shown")
        close.tap()
        let closed = Date()
        XCTAssertTrue(waitForAbsence(popup, timeout: 3), "Close closes the bubble (bars shown)")
        Thread.sleep(forTimeInterval: max(0, 2 - Date().timeIntervalSince(closed)))
        XCTAssertTrue(back(app).exists, "Close leaves the bars shown")

        // Bars shown: a tap on the list closes the bubble and leaves the bars; the next tap hides them.
        showBars(app)
        pressWord(app, wordTarget(app))
        tapList(app)
        XCTAssertTrue(waitForAbsence(popup, timeout: 3), "a tap on the list closes the bubble (bars shown)")
        Thread.sleep(forTimeInterval: 0.5)
        XCTAssertTrue(back(app).exists, "… without hiding the bars")
        tapList(app)
        XCTAssertTrue(waitForAbsence(back(app), timeout: 2), "the next tap hides the bars")

        // 3. The end handle dragged from its dot to the right end of the line below: "SENTENCE", a longer
        // text of the paragraph, a new translation after release; the list did not scroll (the drag's
        // 24 pt down would scroll it past the touch slop). "Release to translate" shows only while the
        // finger is down, inside XCUITest's one blocking gesture: not observable here.
        let sentenceTarget = wordTarget(app)
        let firstWord = pressWord(app, sentenceTarget)
        let firstTranslation = bubbleTranslation(app)
        let placeAtDrag = settledPosition(app)
        let paragraphFrame = element(app, sentenceTarget.id).frame
        // The dot's centre: the handle's frame starts at its anchor (the line's bottom); the dot's
        // centre is 6 + 6 pt below it.
        let dot = endHandle.frame
        let from = window(app).withOffset(CGVector(dx: dot.midX, dy: dot.minY + 12))
        let to = window(app).withOffset(CGVector(dx: paragraphFrame.maxX - 12, dy: dot.minY + 12 + 24))
        from.press(forDuration: 0.2, thenDragTo: to, withVelocity: XCUIGestureVelocity(rawValue: 300), thenHoldForDuration: 0.3)
        XCTAssertTrue(waitUntil(timeout: 5) { header.label == "SENTENCE" }, "the drag makes a sentence: \(header.label)")
        let sentence = selected.label
        XCTAssertGreaterThan(sentence.utf16.count, firstWord.utf16.count, "the selection grew: \"\(firstWord)\" → \"\(sentence)\"")
        XCTAssertTrue(sentenceTarget.text.contains(sentence), "\"\(sentence)\" is a part of \(sentenceTarget.id)")
        let sentenceTranslation = bubbleTranslation(app)
        print("UITests.wordPopup: \"\(sentence)\" → \"\(sentenceTranslation)\"")
        XCTAssertNotEqual(sentenceTranslation, firstTranslation, "a new translation after the release")
        XCTAssertEqual(settledPosition(app), placeAtDrag, "the handle's drag did not scroll")
        XCTAssertEqual(element(app, sentenceTarget.id).frame.minY, paragraphFrame.minY, accuracy: 1, "… the text did not move")
        screenshot(app, "word-popup-sentence")
        // A tap on the end handle keeps the selection and its bubble; a still press on it selects no
        // word (the handle claims the touch at once). Each has a second defence (the tap's handle
        // check, the long press refusing a touch on a handle): only a double break fails them. The
        // bars are not checked: a tap that reached the list would close the bubble without toggling
        // them, so no break could fail such a check.
        func bubbleNow() -> String {
            popup.exists ? "\(header.exists ? header.label : "-") \(selected.exists ? selected.label : "-")" : "no bubble"
        }
        endHandle.tap()
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(bubbleNow(), "SENTENCE \(sentence)", "a tap on a handle keeps the selection and its bubble")
        endHandle.press(forDuration: 0.8)
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(bubbleNow(), "SENTENCE \(sentence)", "a still press on a handle selects no word")
        close.tap()
        _ = waitForAbsence(popup, timeout: 3)

        // Display opened with the bubble open closes it.
        showBars(app)
        pressWord(app, wordTarget(app))
        app.buttons["reader:displaySettingsButton"].tap()
        _ = app.buttons["theme_NIGHT"].isThere(within: 5)
        closeSheet(app)
        XCTAssertFalse(popup.exists, "opening Display closed the bubble")

        // 4. The translator picker opened with the bubble open: the bubble is gone while the sheet
        // shows. Quick Translate; a new long press answers with its canned text.
        showBars(app)
        pressWord(app, wordTarget(app))
        app.buttons["reader:translatorPickerButton"].tap()
        _ = translatorRow(app, "quick_translate").isThere(within: 5)
        XCTAssertFalse(popup.exists, "the picker's opening closed the bubble")
        translatorRow(app, "quick_translate").tap()
        _ = waitForAbsence(translatorRow(app, "quick_translate"), timeout: 5)
        _ = waitForAbsence(back(app), timeout: 6)
        let quickWord = pressWord(app, wordTarget(app))
        XCTAssertTrue(waitUntil(timeout: 30) { self.bodyText(app) == "[QUICK_TRANSLATE] \(quickWord)" },
                      "Quick Translate's text for \"\(quickWord)\": \(bodyText(app))")
        close.tap()
        _ = waitForAbsence(popup, timeout: 3)

        // 5. Display's "Word highlight on tap": there and on; off, a long press opens nothing.
        showBars(app)
        app.buttons["reader:displaySettingsButton"].tap()
        _ = app.buttons["theme_NIGHT"].isThere(within: 5)
        let highlight = app.switches["word_highlight_switch"]
        scrollDisplaySheet(app, until: highlight)
        XCTAssertTrue(highlight.exists, "Word highlight on tap is in Display")
        XCTAssertEqual(highlight.value as? String, "1", "… on")
        closeSheet(app)
        setSwitch(app, "word_highlight_switch", "Word highlight on tap", on: false)
        _ = waitForAbsence(back(app), timeout: 6)
        pressOn(app, wordTarget(app))
        Thread.sleep(forTimeInterval: 1.5)
        XCTAssertFalse(popup.exists, "with the highlight off a long press opens nothing")

        // Not in Settings (its "Reading" section ends with "Show illustrations").
        showBars(app)
        back(app).tap()
        openSettings(app)
        scrollSettings(app, to: app.switches["show_illustrations_switch"])
        XCTAssertFalse(app.switches["word_highlight_switch"].exists, "Word highlight on tap is not in Settings")

        // Leaving and re-entering the reader turns it on again.
        app.buttons["Library"].firstMatch.tap()
        open(app, novel)
        _ = waitUntil(timeout: 60) { self.awaitedOnScreen(app).isEmpty }
        _ = waitForAbsence(back(app), timeout: 6)
        pressWord(app, wordTarget(app))
    }

    // MARK: - Helpers

    /// A point on the chrome element `id` (the bars shown) over a line of the original's text that
    /// lies under it: on the footer at a line's start (no first-line indent by default); on the top
    /// bar 60 % into the column (clear of Back) but no further than the title's middle (the chip and
    /// the buttons follow it), and not on a paragraph's last line, which may end before that.
    private func chromePointOverText(_ app: XCUIApplication, _ id: String, required: Bool = true) -> XCUICoordinate? {
        let chrome = element(app, id).frame
        let rows = snapshotElements(app) { $0.hasPrefix("original_") }
        let topBar = id == "reader_title"
        for dy in [0, 8, -8, 14, -14] as [CGFloat] {
            let y = chrome.midY + dy
            if let row = rows.values.first(where: { $0.frame.minY + 6 < y && $0.frame.maxY - (topBar ? 36 : 6) > y }) {
                // On the top bar, no further than the title's middle: the chip follows the title, and
                // a press a few points from it is the chip's (the title is narrow on a phone).
                let x = topBar
                    ? min(row.frame.minX + row.frame.width * 0.6, chrome.midX) : row.frame.minX + 12
                return window(app).withOffset(CGVector(dx: x, dy: y))
            }
        }
        if required { XCTFail("no line of the original under \(id) at \(chrome.midY): \(rows.mapValues { $0.frame })") }
        return nil
    }

    /// A tap on the list away from the bubble, the handles and the bars.
    private func tapList(_ app: XCUIApplication) {
        let frame = app.windows.firstMatch.frame
        let snapshot = snapshotElements(app) {
            ["reader_word_popup", "selection_handle_start", "selection_handle_end", "reader:backButton", "footer_percent"].contains($0)
        }
        let avoid = snapshot.map { $0.value.frame.insetBy(dx: -40, dy: -40) }
        let x = frame.width * 0.25
        let point = [0.6, 0.55, 0.65, 0.5, 0.7, 0.4, 0.3].map { CGPoint(x: x, y: frame.height * $0) }
            .first { p in !avoid.contains { $0.contains(p) } }
        guard let point else { return XCTFail("no free point on the list: \(snapshot.keys.sorted())") }
        window(app).withOffset(CGVector(dx: point.x, dy: point.y)).tap()
    }
}

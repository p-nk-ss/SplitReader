import XCTest

/// Words saved in the reader and the Words tab: the journey of `testSavedWords`.
@MainActor
final class SavedWordsSmokeUITests: ReaderSmokeTestCase {
    /// Saved words (Plan 4B) on `en-novel.epub`, translated en→de by the real Offline HQ pack
    /// (`TEST_RUNNER_BERGAMOT_PACKS`, as `testWordPopup`; skipped without it): the tab bar, Save in
    /// the word bubble (`word_popup_save`) with its notices (`transient_notice`), then the Words tab —
    /// the list, the search, the detail, the note and the delete. Existence, labels and values only:
    /// no frames, no sizes, nothing that depends on one column or two. On the iPhone the search field
    /// belongs to the list column, so the search runs before the detail is opened.
    func testSavedWords() throws {
        let packs = try enDePacks()
        keepPortrait()
        let app = launch(
            ["-debugFreshData", "-debugImport", books("en-novel.epub"), "-debugTarget", "de", "-debugTranslators"],
            packs: packs)
        waitForCards(app, [novel])

        // 1. The tab bar and the empty state.
        XCTAssertEqual(tabNames(app), ["Library", "Catalog", "Almanac", "Words", "Settings"], "the tabs in order")
        openWordsTab(app)
        let empty = element(app, "words_empty")
        let count = element(app, "words_count")
        XCTAssertTrue(empty.isThere(within: 10), "no words yet")
        XCTAssertEqual(empty.label, "No saved words yet")
        XCTAssertEqual(element(app, "words_empty_hint").label, "Long-press any word in the reader\nto save it to your words.")
        XCTAssertTrue(waitForLabel(count, "0 saved words"), count.label)

        // 2. Save: in the bubble of a word whose translation arrived, then "Saved to dictionary"; the
        // bubble stays.
        app.buttons["Library"].firstMatch.tap()
        openTranslated(app)
        let popup = element(app, "reader_word_popup")
        let save = element(app, "word_popup_save")
        let target = wordTarget(app)
        let w = pressWord(app, target)
        let t = bubbleTranslation(app)
        let word = w.lowercased()
        print("UITests.savedWords: \(target.id) \"\(w)\" → \"\(t)\"")
        XCTAssertTrue(save.exists, "the bubble of a word has Save")
        XCTAssertTrue(save.isEnabled, "… enabled once the translation is there")
        save.tap()
        XCTAssertTrue(noticeReads(app, "Saved to dictionary"), "the notice after Save")
        XCTAssertTrue(popup.exists, "the bubble stays after Save")
        screenshot(app, "saved-word")

        // 3. The same word again.
        save.tap()
        XCTAssertTrue(noticeReads(app, "Already in your dictionary"), "the notice after a second Save")

        // 4. The list: the count, today's group, the row and its language pill.
        element(app, "word_popup_close").tap()
        _ = waitForAbsence(popup, timeout: 3)
        showBars(app)
        back(app).tap()
        openWordsTab(app)
        let rowID = "word_row_en_\(word)"
        let row = element(app, rowID)
        XCTAssertTrue(row.isThere(within: 10), "the saved word's row \(rowID)")
        // The count and the pills come from another list than the row, which may arrive after it.
        XCTAssertTrue(waitForLabel(count, "1 saved word"), count.label)
        XCTAssertTrue(app.staticTexts["TODAY"].exists, "the group of today")
        XCTAssertEqual(row.label, "\(word), \(t)")
        XCTAssertEqual(row.value as? String, "EN")
        XCTAssertTrue(element(app, "words_pill_en").isThere(within: 5), "the EN pill")
        screenshot(app, "words-list")
        // The row's swipe action asks first; Cancel keeps the word. On the iPhone the swipe stops at
        // its Delete button; on the iPad's wider row the same swipe goes all the way, which performs
        // the action at once (the alert shows without a tap). The swipe's button is looked for in the
        // list only, so it can never be the alert's Delete (seen on the iPad: after the swipe the
        // list has no Delete button and the app's only one is the alert's).
        let alert = app.alerts["Delete word"]
        let swipeDelete = app.collectionViews.buttons["Delete"].firstMatch
        row.swipeLeft()
        XCTAssertTrue(waitUntil(timeout: 5) { alert.exists || swipeDelete.exists }, "a swipe on the row shows Delete")
        if !alert.exists { swipeDelete.tap() }
        XCTAssertTrue(alert.isThere(within: 5), "the swipe's Delete asks first")
        alert.buttons["Cancel"].tap()
        // A precondition, not a claim about the app: the system closes an alert on any of its
        // buttons, even with Cancel's action emptied (seen). What the app owns is that the alert
        // stays closed, checked at the next change of the screen below.
        XCTAssertTrue(waitForAbsence(alert, timeout: 5), "precondition: the system closes the alert on Cancel")
        XCTAssertTrue(row.exists, "… and keeps the word")
        XCTAssertEqual(count.label, "1 saved word")

        // 5. The search (Review Focus 3): no match, a prefix of the word, a literal "%".
        let field = searchField(app)
        field.tap()
        field.typeText("zz")
        // The screen changed under the closed alert: a delete still pending would show it again. A
        // query, not an action: an action would let XCUITest's interruption monitor close it.
        XCTAssertFalse(alert.isThere(within: 2), "the cancelled delete's alert does not come back")
        // A search that hides every saved word: "No words match", no hint, the count of every word.
        let noMatch = element(app, "words_no_match")
        XCTAssertTrue(noMatch.isThere(within: 5), "\"zz\" finds nothing")
        XCTAssertEqual(noMatch.label, "No words match")
        XCTAssertFalse(empty.exists, "… which is not \"No saved words yet\"")
        XCTAssertFalse(element(app, "words_empty_hint").exists, "… and has no hint")
        XCTAssertEqual(count.label, "1 saved word")
        let prefix = String(word.prefix(2))
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 2) + prefix)
        // XCUITest's own wait on purpose: on the way from "zz" the field was empty for a moment and that
        // list holds the row too. Its first look comes about a second later, when the list of the
        // prefix is there; nothing on screen tells the two lists apart.
        XCTAssertTrue(row.waitForExistence(timeout: 5), "\"\(prefix)\" finds the word")
        XCTAssertFalse(noMatch.exists, "… and the list is not empty")
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: prefix.count) + "%")
        XCTAssertTrue(noMatch.isThere(within: 5), "\"%\" is literal and finds nothing")
        // The search ends as a user ends it. On the iPhone (iOS 26) the focused field has a "Close"
        // button beside it in the navigation bar (the old "Cancel"), which empties the search. It is
        // the system's button, not the app's: its absence is a precondition failure, not an app
        // failure. On the iPad there is none (only the field's own "Clear text"), so the field is
        // emptied.
        if UIDevice.current.userInterfaceIdiom == .phone {
            let close = app.navigationBars["Words"].buttons["Close"]
            guard close.isThere(within: 5) else {
                XCTFail("precondition: the system's Close button beside the focused search field is missing (iOS changed it?)")
                return
            }
            close.tap()
            XCTAssertTrue(row.isThere(within: 5), "Close ends the search and lists the word again")
        } else {
            field.typeText(XCUIKeyboardKey.delete.rawValue)
            XCTAssertTrue(row.isThere(within: 5), "the search emptied lists the word again")
        }

        // 6. The detail.
        row.tap()
        let detailWord = element(app, "word_detail_word")
        XCTAssertTrue(detailWord.isThere(within: 5), "the row opens the detail")
        XCTAssertEqual(detailWord.label, word)
        XCTAssertEqual(element(app, "word_detail_translation").label, t)
        let chapter = Int(target.id.split(separator: "_")[1]) ?? -1
        XCTAssertEqual(element(app, "word_detail_book").label, "\(novel) · ch. \(chapter + 1)")
        XCTAssertTrue(element(app, "word_detail_context").label.hasPrefix("\""), "the context is quoted")
        screenshot(app, "word-detail")

        // 7. The note.
        element(app, "word_detail_add_note").tap()
        let noteField = element(app, "word_note_field")
        XCTAssertTrue(noteField.isThere(within: 5), "Add note opens the note sheet")
        noteField.tap()
        noteField.typeText("remember the ferry")
        // The toolbar button and its inner button share the identifier.
        app.buttons["word_note_save"].firstMatch.tap()
        XCTAssertTrue(noticeReads(app, "Note saved"), "the notice after the note's Save")
        let note = element(app, "word_detail_note")
        XCTAssertTrue(note.isThere(within: 5), "the note shows in the detail")
        XCTAssertEqual(note.label, "remember the ferry")

        // 8. The delete: the alert, then "Word deleted" and the empty list (the iPhone's detail pops
        // back to it; the iPad's list column shows it).
        element(app, "word_detail_delete").tap()
        XCTAssertTrue(alert.isThere(within: 5), "Delete asks first")
        XCTAssertTrue(alert.staticTexts["\"\(word)\" will be removed from your dictionary."].exists,
                      "the alert's message: \(alert.staticTexts.allElementsBoundByIndex.map(\.label))")
        alert.buttons["Delete"].tap()
        XCTAssertTrue(noticeReads(app, "Word deleted"), "the notice after the delete")
        XCTAssertTrue(empty.isThere(within: 5), "no words left")
        XCTAssertTrue(waitForLabel(count, "0 saved words"), count.label)
    }
}

import XCTest

/// The reader with translation: the journey of `testTranslation`.
@MainActor
final class TranslationSmokeUITests: ReaderSmokeTestCase {
    /// mixed-lang.epub: one English chapter with letters in German, French, Latin and Russian.
    private let mixedBook = "Letters in Many Tongues"
    /// fi-book.epub: Finnish, a language Offline HQ has no pack for.
    private let finnishBook = "Syksyn ilta Helsingissä"
    /// The `-debugPackDelay` of `testTranslation`'s drags over awaited rows (step 3): long enough for
    /// several of them.
    private static let dragsPackDelaySeconds = 12

    /// The reader with translation, en→de through Offline HQ from the local packs folder
    /// (`TEST_RUNNER_BERGAMOT_PACKS=<repo>/ios/tools/bergamot/packs`, holding `ende` from
    /// `fetch-pack.sh en de`; skipped without it). The target is German from the launch
    /// (`-debugTarget de`, ruling P4: the default target has no local pack); the picker sets it again
    /// in step 6. Translations are read from `translation_<c>_<p>` (its label is the text, or
    /// "Translating" while awaited).
    func testTranslation() throws {
        let packs = try enDePacks()
        let pad = UIDevice.current.userInterfaceIdiom == .pad
        keepPortrait()
        var app = launchFresh(packs: packs)

        // 1. Open the book: the pack downloads under the progress pill, then the first paragraph's
        // translation arrives; the footer reads "EN → DE".
        // 2, first half: the paragraph on top and its frame before any translation.
        let first = openFast(app, novel)
        let firstOriginal = element(app, "original_0_0")
        let firstTranslation = element(app, "translation_0_0")
        let topBefore = Place(first["reader_position"]?.value ?? "")
        let frameBefore = first["original_0_0"]?.frame ?? .zero
        XCTAssertNotNil(topBefore)
        XCTAssertEqual(first["translation_0_0"]?.label, awaited, "read before the translations arrived")
        // The pill while the pack downloads and the first segment is translated: its labels as they go.
        var pillLabels: [String] = []
        _ = waitUntil(timeout: 60, every: 0.1) {
            let pill = self.snapshotElements(app) { $0 == "translation_banner" }["translation_banner"]
            if let label = pill?.label, !pillLabels.contains(label) {
                pillLabels.append(label)
                if pillLabels.count == 1 { self.screenshot(app, "translation-pill") }
            }
            return pill == nil && !pillLabels.isEmpty
        }
        print("UITests.pill: \(pillLabels)")
        XCTAssertFalse(pillLabels.isEmpty, "the progress pill")
        XCTAssertTrue(waitUntil(timeout: 240) { firstTranslation.label != self.awaited }, "the first translation arrives")
        XCTAssertFalse(firstTranslation.label.isEmpty)
        XCTAssertNotEqual(firstTranslation.label, firstOriginal.label, "the translation is not the original")
        print("UITests.firstTranslation: \(firstTranslation.label)")
        showBars(app)
        XCTAssertEqual(element(app, "footer_languages").label, "EN → DE")

        // 2. The paragraph on top did not move while its translation arrived. This and step 3 cover the
        // places this test reaches (a masthead or most of the top row on screen); the sliver case — less
        // than half of the top row visible, where UIKit itself moves the text — is the unit tests'
        // (`ReaderListLayoutTests`, "the paragraph across the top edge grows …" and the seeded changes).
        let topAfter = settledPosition(app)
        XCTAssertEqual(topAfter, topBefore, "the place is unchanged by the translations")
        XCTAssertEqual(firstOriginal.frame.minY, frameBefore.minY, accuracy: 1,
                       "the paragraph on top kept its top: \(frameBefore.minY) → \(firstOriginal.frame.minY)")
        XCTAssertTrue(waitUntil(timeout: 120) { self.awaitedOnScreen(app).isEmpty }, "the first screen is translated")
        hideBars(app)
        Thread.sleep(forTimeInterval: 0.5)  // the bars' fade (0.25 s) is over
        screenshot(app, "two-columns")

        // The yardstick for step 3: a slow drag over translated rows (the touch slop makes the text
        // travel less than the finger).
        let screen = app.windows.firstMatch.frame.height
        let dragTravel = dragAndMeasure(app, by: -200, what: "yardstick", from: rowTops(app)).travel
        XCTAssertGreaterThan(dragTravel, 150, "a slow drag moves the text")

        // Once the pack is in, the simulator translates a screen in well under a second and the
        // engine's look-ahead (8 paragraphs) keeps ahead of any slow drag: translations arrive on
        // screen only while the pack is being installed. Steps 3b and 3 each start from fresh data
        // for that window.

        // 3b. A finger rests on the text from the moment the book shows, while the pack installs: the
        // rows whose translations arrive under it wait (no scroll callback ends a resting finger) and
        // are filled once it lifts — the touch's end flushes them; the place does not move.
        app = launchFresh(packs: packs)
        let atPress = openFast(app, novel)
        let awaitedAtPress = awaitedOnScreen(app)
        XCTAssertFalse(awaitedAtPress.isEmpty, "the finger goes down while the first screen is awaited")
        center(app).withOffset(CGVector(dx: 0, dy: screen * 0.2)).press(forDuration: 10)
        let filledAfterLift = waitUntil(timeout: 5) { self.awaitedOnScreen(app).isEmpty }
        print("UITests.restingFinger: awaited at the press \(awaitedAtPress), filled \(filledAfterLift), still awaited \(awaitedOnScreen(app))")
        XCTAssertTrue(filledAfterLift, "rows that waited under the finger are filled after it lifted")
        XCTAssertEqual(settledPosition(app), Place(atPress["reader_position"]?.value ?? ""), "the place did not move")
        XCTAssertEqual(element(app, "original_0_0").frame.minY, atPress["original_0_0"]?.frame.minY ?? 0, accuracy: 1,
                       "the paragraph on top kept its top")

        // 3. Slow drags from the moment the book shows, while the pack installs and the translations
        // arrive: each moves the text exactly with the finger (± 10 pt of the yardstick). They go forward
        // and back at the book's start, where paragraph 0 stays on top: only there is every drag's travel
        // exact whenever the translations come. A row they make taller while it is on top pushes the rows
        // below it down by a line, so across two rows a drag they arrive in measures a line less, rightly.
        // They start a little below the book's top: a drag back never reaches it, where the list stops and
        // a shift could not show. Each drag is measured from where the one before it left the text, so a
        // shift between two drags shows too. The pack's model comes `dragsPackDelaySeconds` late, for several drags
        // (about 3 s each) over awaited rows.
        app = launchFresh(packs: packs, packDelay: Self.dragsPackDelaySeconds)
        _ = openFast(app, novel)
        var dragsWhileAwaited = 0
        dragText(app, by: -35, hold: true)
        _ = settledPosition(app)
        var tops = rowTops(app)
        for step in 0..<30 {
            let forward = step.isMultiple(of: 2)
            if forward && awaitedOnScreen(app).isEmpty { break }
            let what = "awaited drag \(step)"
            let (travel, awaitedBefore, end) = dragAndMeasure(app, by: forward ? -200 : 200, what: what, from: tops)
            tops = end
            if awaitedBefore > 0 { dragsWhileAwaited += 1 }
            XCTAssertEqual(travel, forward ? dragTravel : -dragTravel, accuracy: 10,
                           "\(what): the paragraph on top moved \(travel) pt, the yardstick \(dragTravel) pt")
            XCTAssertTrue(position(app).sameParagraph(Place(0, 0, 0)), "\(what): paragraph 0 is on top")
        }
        print("UITests.translationDrag: \(dragsWhileAwaited) drags ran while translations were awaited")
        XCTAssertGreaterThan(dragsWhileAwaited, 0, "some drags ran while translations were still awaited")
        XCTAssertTrue(awaitedOnScreen(app).isEmpty, "the translations arrived among the drags")

        // Nothing moved after the last of them either: paragraph 0 is where it left it.
        XCTAssertEqual(element(app, "original_0_0").frame.minY, tops["original_0_0"] ?? .infinity, accuracy: 1,
                       "the text stayed after the last awaited drag")

        // Then two screens forward over the filled rows, and at rest the place stays.
        tops = rowTops(app)
        var travelled: CGFloat = 0
        var step = 0
        while travelled < 2 * screen, step < 30 {
            let (travel, _, end) = dragAndMeasure(app, by: -200, what: "drag \(step)", from: tops)
            tops = end
            XCTAssertEqual(travel, dragTravel, accuracy: 10,
                           "drag \(step): the paragraph on top moved \(travel) pt, the yardstick \(dragTravel) pt")
            travelled += travel
            step += 1
        }
        let restingTop = settledPosition(app)
        let restingFrame = element(app, "original_\(restingTop.chapter)_\(restingTop.paragraph)").frame
        XCTAssertTrue(waitUntil(timeout: 120) { self.awaitedOnScreen(app).isEmpty }, "the screen fills at rest")
        XCTAssertEqual(settledPosition(app), restingTop, "the rows filling at rest leave the place alone")
        XCTAssertEqual(element(app, "original_\(restingTop.chapter)_\(restingTop.paragraph)").frame.minY,
                       restingFrame.minY, accuracy: 1, "… and the paragraph on top where it was")

        // 4. Display → "Show translation" off: one column, the same paragraph on top (scrolled into by
        // no more than before: a row that became shorter keeps its last point at the top); on: two
        // columns with the translations shown again, back at the one-column place to the point.
        // Across `reloadData` UIKit keeps the row on top by itself but not the offset into it
        // (measured without the re-jump: 0:6:100 → 0:6:100 → 0:6:268), so only the offset tells the
        // re-jump is there.
        let beforeOff = settledPosition(app)
        setSwitch(app, "show_translation_switch", "Show translation", on: false)
        let whileOff = settledPosition(app)
        XCTAssertTrue(whileOff.keptOrClamped(beforeOff), "one column: \(whileOff), before \(beforeOff)")
        assertOnTop(app, whileOff, "one column")
        XCTAssertEqual(rowsOnScreen(app, "translation_").count, 0, "one column: no translation shown")
        XCTAssertFalse(element(app, "split_divider").exists, "one column: no divider")
        setSwitch(app, "show_translation_switch", "Show translation", on: true)
        XCTAssertFalse(rowsOnScreen(app, "translation_").isEmpty, "two columns again")
        // Shown again (the installed pack would translate them again within this wait if they had
        // been dropped: this does not tell a kept translation from a new one).
        XCTAssertTrue(waitUntil(timeout: 30) { self.awaitedOnScreen(app).isEmpty }, "the translations are shown again")
        let whileOn = settledPosition(app)
        print("UITests.toggle: before \(beforeOff), off \(whileOff), on \(whileOn)")
        XCTAssertTrue(whileOn.samePlace(whileOff), "two columns: \(whileOn), one column \(whileOff)")
        assertOnTop(app, whileOn, "two columns again")
        // The Display sheet opened and closed over the reader left its translation running.
        assertTranslationsStillArrive(app, "after the Display sheet")

        // Night, for the screenshot; then Paper again.
        setTheme(app, "theme_NIGHT")
        hideBars(app)
        Thread.sleep(forTimeInterval: 0.5)
        screenshot(app, "two-columns-night")
        setTheme(app, "theme_PAPER")

        // 5. The divider: a vertical drag that starts on its strip scrolls the list and leaves the
        // ratio; a horizontal drag on the grip changes the ratio and moves the rule, and the same
        // paragraph is on top (its offset into it is not checked: this step passed with the re-jump
        // removed, controller ruling R13). The relaunch below brings the ratio back. That a ratio
        // change re-jumps to the place shown is pinned by ReaderListTranslationTests' "a change of
        // the ratio, of shown or of the target re-lays every row out through the place-kept path".
        let divider = element(app, "split_divider")
        XCTAssertTrue(divider.isThere(within: 5), "the divider")
        let ratioBefore = divider.value as? String
        let ruleBefore = divider.frame.midX
        let beforeScroll = settledPosition(app)
        let onStrip = divider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
        onStrip.press(forDuration: 0.5, thenDragTo: onStrip.withOffset(CGVector(dx: 0, dy: -200)),
                      withVelocity: XCUIGestureVelocity(rawValue: 300), thenHoldForDuration: 0.5)
        let afterScroll = settledPosition(app)
        XCTAssertGreaterThan(afterScroll, beforeScroll, "a vertical drag from the strip scrolls the list")
        XCTAssertEqual(divider.value as? String, ratioBefore, "… and leaves the ratio")
        let grip = divider.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        grip.press(forDuration: 0.3, thenDragTo: grip.withOffset(CGVector(dx: 80, dy: 0)),
                   withVelocity: XCUIGestureVelocity(rawValue: 300), thenHoldForDuration: 0.3)
        let afterDivider = settledPosition(app)
        let ratioAfter = divider.value as? String
        print("UITests.divider: \(ratioBefore ?? "nil") → \(ratioAfter ?? "nil"), rule \(ruleBefore) → \(divider.frame.midX), place \(afterScroll) → \(afterDivider)")
        XCTAssertNotEqual(ratioAfter, ratioBefore, "a horizontal drag on the grip changes the ratio")
        XCTAssertGreaterThan(divider.frame.midX, ruleBefore + 40, "the rule moved right")
        // The same paragraph on top; the offset check is one-sided and cannot fail here (R13).
        XCTAssertTrue(afterDivider.keptOrClamped(afterScroll), "after the divider: \(afterDivider), before \(afterScroll)")
        assertOnTop(app, afterDivider, "after the divider")
        XCTAssertTrue(waitUntil(timeout: 120) { self.awaitedOnScreen(app).isEmpty }, "the rows at the new ratio are translated")
        let topText = element(app, "translation_\(afterDivider.chapter)_\(afterDivider.paragraph)").label

        // Relaunch: the place, the ratio and the translations are back. (Whether they come from the
        // cache cannot be told here: the installed pack translates the screen again within a
        // second. The cache after a restart is 2A's `OfflineHQEndToEndTests` and the repository's
        // unit tests.)
        sendToBackgroundAndTerminate(app)
        app = launch([], packs: packs)
        waitForCards(app, [novel, mixedBook, finnishBook])
        open(app, novel)
        let relaunched = position(app)
        let relaunchTop = element(app, "translation_\(relaunched.chapter)_\(relaunched.paragraph)")
        XCTAssertTrue(waitUntil(timeout: 30) { relaunchTop.exists && relaunchTop.label != self.awaited },
                      "the translation on top is shown after the relaunch")
        let reopened = settledPosition(app)
        XCTAssertTrue(reopened.samePlace(afterDivider), "relaunch: \(reopened), before \(afterDivider)")
        XCTAssertEqual(element(app, "translation_\(reopened.chapter)_\(reopened.paragraph)").label, topText, "the same translation")
        XCTAssertEqual(element(app, "split_divider").value as? String, ratioAfter, "the ratio is back")

        // 6. Language chip → FROM → Deutsch on an English book: the translations are discarded
        // (German into English); FROM → AUTO, TO → Deutsch: they return.
        let top = settledPosition(app)
        let topTranslation = element(app, "translation_\(top.chapter)_\(top.paragraph)")
        let german = topTranslation.label
        openLanguagePicker(app)
        let fromTab = app.buttons["language_tab_source"]
        XCTAssertTrue(fromTab.isThere(within: 5))
        fromTab.tap()
        XCTAssertTrue(app.staticTexts["Book's language"].isThere(within: 5))
        screenshot(app, "picker-from")
        pickLanguage(app, "language_de")
        XCTAssertTrue(waitUntil(timeout: 30) { topTranslation.label != german }, "another source discards the translations")
        showBars(app)
        XCTAssertEqual(element(app, "footer_languages").label, "DE → EN")
        openLanguagePicker(app)
        app.buttons["language_tab_source"].tap()
        pickLanguage(app, "language_auto")
        openLanguagePicker(app)
        app.buttons["language_tab_target"].tap()
        XCTAssertTrue(app.staticTexts["Translate into"].isThere(within: 5))
        let status = element(app, "language_model_status")
        XCTAssertTrue(status.isThere(within: 10), "the pack's line")
        screenshot(app, "picker-to")
        pickLanguage(app, "language_de")
        XCTAssertTrue(waitUntil(timeout: 60) { topTranslation.label == german }, "AUTO and Deutsch again: the translations return")
        showBars(app)
        XCTAssertEqual(element(app, "footer_languages").label, "EN → DE")
        XCTAssertTrue(settledPosition(app).sameParagraph(top), "the languages changed no place")
        // The picker opened and dismissed without a choice leaves the translation running.
        openLanguagePicker(app)
        dismissLanguagePicker(app)
        assertTranslationsStillArrive(app, "after the language picker")

        // 8. Rotation (iPad), twice: from a place deep in a long top row (deeper than the row will be in
        // landscape) and from one about 15 pt into it (`aim` picks and places the paragraph). Landscape
        // shows the same paragraph, scrolled into by the place's offset or, where the wider row is
        // shorter than that, by its last point (the jump's clamp, R2 — decided from the landscape row's
        // measured height). Back in portrait within the jump's 10 s hold, the place is the one before
        // the rotation: the hold keeps the jump's own target (`placeBeforeChange` returns it while the
        // hold runs) and only applies it clamped; after the hold, the place seen in landscape.
        if pad {
            var cases: [Bool] = []
            for deep in [true, false] {
                cases.append(rotateAndBack(app, deep: deep))
            }
            XCTAssertEqual(cases, [true, false], "the deep place clamps in landscape, the shallow one does not")
        }

        // A paragraph in another language (French, no fr→de pack here): a tap on its download button
        // asks for the pack and leaves the bars alone.
        showBars(app)
        back(app).tap()
        open(app, mixedBook)
        let download = app.buttons["Download and translate"].firstMatch
        for _ in 0..<6 where !(download.exists && download.isHittable && download.frame.maxY < app.windows.firstMatch.frame.maxY - 80) {
            dragText(app, by: -200, hold: true)
        }
        XCTAssertTrue(download.exists && download.isHittable, "the French paragraph's download button")
        hideBars(app)
        download.tap()
        // Read well inside the bars' 3.5 s: bars shown by the tap would still be there.
        Thread.sleep(forTimeInterval: 1)
        XCTAssertFalse(back(app).exists, "a tap on the download button does not show the bars")
        // Other letters (Russian) may show the same button: the tapped one changes its text.
        let asked = app.buttons.matching(NSPredicate(
            format: "label BEGINSWITH 'Download' AND label != 'Download and translate'"))
        XCTAssertTrue(waitUntil(timeout: 10) { asked.count > 0 }, "the tap asked for the pack")

        // 7. A Finnish book: one column, "NOT TRANSLATED" with the bars, footer "FI → —".
        showBars(app)
        back(app).tap()
        open(app, finnishBook)
        showBars(app)
        XCTAssertTrue(element(app, "untranslated_banner").isThere(within: 10), "the untranslated banner")
        XCTAssertTrue(app.staticTexts["NOT TRANSLATED"].exists)
        XCTAssertEqual(element(app, "footer_languages").label, "FI → —")
        XCTAssertEqual(rowsOnScreen(app, "translation_").count, 0, "one column")
        XCTAssertFalse(element(app, "split_divider").exists, "no divider")
        screenshot(app, "untranslated")
    }

    // MARK: - Helpers

    /// Fresh data, the three books of `testTranslation` imported, the target German, packs from
    /// `packs`, each pack's model `packDelay` seconds late.
    private func launchFresh(packs: String, packDelay: Int = 0) -> XCUIApplication {
        let app = launch(
            ["-debugFreshData", "-debugImport", books("en-novel.epub", "mixed-lang.epub", "fi-book.epub"),
             "-debugTarget", "de", "-debugPackDelay", "\(packDelay)"],
            packs: packs)
        waitForCards(app, [novel, mixedBook, finnishBook])
        return app
    }

    /// Opens `title` and returns the first state of its first paragraph, read from snapshots taken
    /// every 0.1 s (XCUITest's own waits poll once a second; the local pack installs and the first
    /// screen is translated within a few seconds).
    private func openFast(_ app: XCUIApplication, _ title: String) -> [String: (frame: CGRect, label: String, value: String)] {
        let book = card(app, title)
        XCTAssertTrue(book.isThere(within: 30), "no card for \(title)")
        book.tap()
        let ids: Set = ["reader_position", "original_0_0", "translation_0_0"]
        var first: [String: (frame: CGRect, label: String, value: String)] = [:]
        XCTAssertTrue(waitUntil(timeout: 30, every: 0.1) {
            first = self.snapshotElements(app) { ids.contains($0) }
            return first.count == ids.count
        }, "\(title) opens in two columns: \(first.keys.sorted())")
        return first
    }

    /// One slow drag by `dy` points (negative: forward) that rests before it lifts. `start`: the rows'
    /// tops before it (the previous drag's `end`, so a shift between the two is measured too). Returns how
    /// far the paragraph on top afterwards moved (forward: positive), how many translations on screen were
    /// awaited just before the finger went down, and the rows' tops at the end.
    private func dragAndMeasure(
        _ app: XCUIApplication, by dy: CGFloat, what: String, from start: [String: CGFloat]
    ) -> (travel: CGFloat, awaitedBefore: Int, end: [String: CGFloat]) {
        let awaitedBefore = awaitedOnScreen(app).count
        dragText(app, by: dy, hold: true)
        let awaitedAtLift = awaitedOnScreen(app).count
        let top = settledPosition(app)
        let end = rowTops(app)
        let id = "original_\(top.chapter)_\(top.paragraph)"
        guard let from = start[id], let to = end[id] else {
            XCTFail("\(what): \(id), now on top, is missing from the rows read \(start[id] == nil ? "before" : "after") the drag")
            return (0, awaitedBefore, end)
        }
        let travel = from - to
        // Which side of the drag the translations came on: awaited before the finger, after it, at rest.
        print("UITests.translationDrag \(what): \(id) moved \(travel) pt, awaited \(awaitedBefore) before the finger, \(awaitedAtLift) after the lift, \(awaitedOnScreen(app).count) at rest")
        // A masthead on top names the paragraph below it (offset 0), which is then not at the top edge.
        let masthead = element(app, "masthead_\(top.chapter)")
        let mastheadOnTop = top.paragraph == 0 && masthead.exists && masthead.frame.maxY > topOfList(app) + 1
        if !mastheadOnTop { assertOnTop(app, top, what) }
        return (travel, awaitedBefore, end)
    }

    /// Flings forward to rows more than 20 paragraphs past the place (beyond the engine's look-ahead
    /// of 8 and anything translated so far), then waits for their translations: the book's
    /// translation still runs. A closed model would leave them awaited for ever.
    private func assertTranslationsStillArrive(_ app: XCUIApplication, _ what: String) {
        hideBars(app)
        let start = settledPosition(app)
        var now = start
        let window = app.windows.firstMatch
        for _ in 0..<12 where paragraphOrdinal(now) - paragraphOrdinal(start) <= 20 {
            // A long fast stroke flings farther than `swipeUp(velocity: .fast)`.
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)).press(
                forDuration: 0.05, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)),
                withVelocity: XCUIGestureVelocity(rawValue: 5000), thenHoldForDuration: 0)
            now = settledPosition(app)
        }
        XCTAssertGreaterThan(paragraphOrdinal(now) - paragraphOrdinal(start), 20, "\(what): flung past the translated rows")
        let arrived = waitUntil(timeout: 30) { self.awaitedOnScreen(app).isEmpty }
        print("UITests.stillArrive \(what): \(start) → \(now), arrived \(arrived)")
        XCTAssertTrue(arrived, "\(what): the translations of rows never shown before arrive")
    }

    /// The height of the row of `place`'s paragraph now: from its top to the next row's top (a
    /// paragraph's text view sits `TextBlockView.inkOutset`, 4 pt, above its row; a masthead's element
    /// is its row).
    private func rowHeight(_ app: XCUIApplication, _ place: Place) -> CGFloat {
        let rows = snapshotElements(app) { $0.hasPrefix("original_") || $0.hasPrefix("masthead_") }
        func top(_ id: String) -> CGFloat? {
            guard let frame = rows[id]?.frame else { return nil }
            return id.hasPrefix("masthead_") ? frame.minY : frame.minY + 4
        }
        let id = "original_\(place.chapter)_\(place.paragraph)"
        guard let mine = top(id) else {
            XCTFail("\(id) is not on screen")
            return 0
        }
        let next = rows.keys.compactMap { top($0) }.filter { $0 > mine + 1 }.min()
        guard let next else {
            XCTFail("no row below \(id)")
            return 0
        }
        return next - mine
    }

    /// Brings a paragraph at least `minRow` pt tall (in portrait) to the top, scrolled into by
    /// `depth(its row height)` pt within 8 pt: a shorter paragraph on top is scrolled past first, and a
    /// drag that ends off the aim (or on another paragraph) is followed by another, up to 5 drags.
    /// Returns the place reached and its row's height.
    private func aim(_ app: XCUIApplication, minRow: CGFloat, depth: (CGFloat) -> Int) -> (Place, CGFloat) {
        var place = settledPosition(app)
        for attempt in 0..<5 {
            let row = rowHeight(app, place)
            if row < minRow {
                // Past this paragraph: its rest, plus the touch slop and a little more.
                dragText(app, by: -(row - CGFloat(place.offset) + 20), hold: true)
                print("UITests.aim \(attempt): \(place) is \(row) pt, under \(minRow): scrolled past")
                place = settledPosition(app)
                continue
            }
            let wanted = depth(row)
            if abs(place.offset - wanted) <= 8 { return (place, row) }
            let move = CGFloat(wanted - place.offset)
            // A slow drag moves the text by the finger's travel less the 10 pt touch slop.
            dragText(app, by: move > 0 ? -(move + 10) : -(move - 10), hold: true)
            let now = settledPosition(app)
            print("UITests.aim \(attempt): \(place) → \(now), wanted offset \(wanted) in a \(row) pt row")
            place = now
        }
        let row = rowHeight(app, place)
        XCTFail("no paragraph of at least \(minRow) pt brought to its aim within 5 drags: \(place), row \(row) pt")
        return (place, row)
    }

    /// Step 8, once: brings a long paragraph to the top, scrolled into by its row's height less 15 pt
    /// (`deep`: deeper than the row will be in landscape, where the wider columns take at least one
    /// line less) or by about 15 pt, rotates to landscape and back, and checks the places. Returns
    /// whether landscape clamped the offset.
    private func rotateAndBack(_ app: XCUIApplication, deep: Bool) -> Bool {
        // At least 120 pt in portrait: four lines or more, so landscape's wider columns take a line off.
        let (before, portraitRow) = aim(app, minRow: deep ? 120 : 60) { row in deep ? Int(row) - 15 : 15 }
        let rotated = Date()
        rotate(app, to: .landscapeLeft)
        let landscape = settledPosition(app)
        let landscapeRow = rowHeight(app, landscape)
        let lastPoint = max(0, Int(landscapeRow) - 1)
        let clamped = before.offset > lastPoint
        print("UITests.rotation \(deep ? "deep" : "shallow"): before \(before) (row \(portraitRow)), landscape \(landscape) (row \(landscapeRow), clamped \(clamped))")
        XCTAssertTrue(landscape.sameParagraph(before), "landscape: \(landscape), before \(before)")
        XCTAssertEqual(Double(landscape.offset), Double(min(before.offset, lastPoint)), accuracy: 1,
                       "landscape: \(landscape), before \(before), the landscape row \(landscapeRow) pt")
        assertOnTop(app, landscape, "landscape")
        XCTAssertTrue(element(app, "translation_\(landscape.chapter)_\(landscape.paragraph)").exists, "two columns in landscape")
        if deep {
            // In landscape on this simulator the app's screenshot comes out sideways and cropped; the
            // window's is whole but still sideways (its top to the right): turn it upright when
            // viewing (`sips -r 270`).
            screenshot(app, "two-columns-landscape", of: app.windows.firstMatch)
        }
        // Back in portrait. Within the landscape jump's 10 s hold the hold's own target comes back: the
        // place before the rotation. After the hold the place seen in landscape is kept. Around the
        // deadline (the hold starts a little after `rotated`) either may come.
        let elapsed = Date().timeIntervalSince(rotated)
        rotate(app, to: .portrait)
        let portrait = settledPosition(app)
        print("UITests.rotation \(deep ? "deep" : "shallow"): portrait again \(portrait), \(String(format: "%.1f", elapsed)) s after the rotation")
        if elapsed < 8.5 {
            XCTAssertTrue(portrait.samePlace(before), "portrait again within the hold: \(portrait), before the rotation \(before)")
        } else if elapsed > 11.5 {
            XCTAssertTrue(portrait.samePlace(landscape), "portrait again after the hold: \(portrait), landscape \(landscape)")
        } else {
            XCTAssertTrue(portrait.samePlace(before) || portrait.samePlace(landscape),
                          "portrait again near the hold's end: \(portrait), before \(before), landscape \(landscape)")
        }
        assertOnTop(app, portrait, "portrait again")
        XCTAssertTrue(element(app, "translation_\(portrait.chapter)_\(portrait.paragraph)").exists, "two columns again")
        return clamped
    }

    /// Display → the theme `id`.
    private func setTheme(_ app: XCUIApplication, _ id: String) {
        showBars(app)
        app.buttons["reader:displaySettingsButton"].tap()
        let theme = app.buttons[id]
        XCTAssertTrue(theme.isThere(within: 5))
        theme.tap()
        closeSheet(app)
        _ = settledPosition(app)
    }

    /// The language chip in the top bar opens the picker.
    private func openLanguagePicker(_ app: XCUIApplication) {
        showBars(app)
        app.buttons["reader:languageChip"].tap()
        XCTAssertTrue(app.buttons["language_tab_source"].isThere(within: 5), "the language picker")
    }

    /// Picks the tile `id` (scrolled to if needed); picking closes the sheet.
    private func pickLanguage(_ app: XCUIApplication, _ id: String) {
        let tile = app.buttons[id]
        XCTAssertTrue(tile.isThere(within: 5), id)
        let screen = app.windows.firstMatch.frame
        for _ in 0..<6 where !tile.isHittable || tile.frame.maxY > screen.maxY - 60 {
            app.scrollViews.containing(.button, identifier: id).firstMatch.swipeUp(velocity: .slow)
        }
        tile.tap()
        XCTAssertTrue(waitForAbsence(app.buttons["language_tab_source"], timeout: 5), "picking closes the picker")
        _ = settledPosition(app)
    }

    /// Drags the language picker down by its tabs until it closes.
    private func dismissLanguagePicker(_ app: XCUIApplication) {
        let bottom = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 1))
        for _ in 0..<3 where app.buttons["language_tab_source"].exists {
            app.buttons["language_tab_source"].coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                .press(forDuration: 0.1, thenDragTo: bottom)
            _ = waitForAbsence(app.buttons["language_tab_source"], timeout: 2)
        }
        XCTAssertTrue(waitForAbsence(app.buttons["language_tab_source"], timeout: 5), "the picker closed")
        _ = settledPosition(app)
    }
}

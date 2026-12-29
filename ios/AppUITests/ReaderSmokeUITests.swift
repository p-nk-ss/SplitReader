import ObjectiveC
import XCTest

/// The reader end to end on a simulator (XCTest: UI tests cannot run under Swift Testing). Fresh
/// data (`-debugFreshData`); `en-novel.epub` (22 chapters, the fixture with the most),
/// `short-novel.epub` (one chapter, longer than a screen: `image-chapter.epub`'s picture is 1×1 and
/// its three paragraphs fit one screen, so it never reaches the end-of-book state) and
/// `full-features.fb2` (one picture) are imported by `-debugImport`. Run on "iPhone 17" and
/// "iPad Pro 11-inch (M5)". Translation, words, speech, sessions and bookmarks have journeys of
/// their own.
@MainActor
final class ReaderSmokeUITests: ReaderSmokeTestCase {
    private var novelChapters: Int { Self.novelChapterSizes.count }
    private let fb2Book = "The Complete Letters" // full-features.fb2: a picture before chapter 2's paragraph 2

    func testReader() {
        keepPortrait()
        var app = launch(["-debugFreshData", "-debugImport", books("en-novel.epub", "short-novel.epub", "full-features.fb2")])
        waitForCards(app, [novel, shortBook, fb2Book])

        // 1. A book never read opens at its top: the first masthead on screen, CH 1 OF n, 0 %.
        open(app, novel)
        XCTAssertEqual(position(app), Place(0, 0, 0), "a book never read opens at its start")
        let firstMasthead = element(app, "masthead_0")
        XCTAssertTrue(firstMasthead.isThere(within: 5))
        XCTAssertTrue(onScreen(app, firstMasthead), "the first masthead is on screen")
        XCTAssertEqual(firstMasthead.label, "Chapter 1, Chapter 1 — The Ferry")
        showBars(app)
        XCTAssertTrue(app.staticTexts["CH 1 OF \(novelChapters)"].exists)
        XCTAssertEqual(element(app, "footer_percent").label, "0%")
        screenshot(app, "paper-bars")
        // No pack can download here (`noPacks`): the failure shows as the full card under the bars.
        XCTAssertTrue(element(app, "translation_error_banner").isThere(within: 10), "the failure's card")
        screenshot(app, "translation-error-card")

        // 8, first half. The bars hide by themselves 3.5 s after they show; then one tap shows them
        // and the next (well inside the 3.5 s) hides them, and they stay hidden: one toggle per tap.
        // This is the UI tests' one wall-clock check of the bars' timer. What holds the bars (a sheet,
        // the word bubble, a persistent failure, the needs-download card) is proved on a manual clock
        // by `ReaderViewModelLifecycleTests` and `ReaderChromeTests`.
        XCTAssertTrue(waitForAbsence(back(app), timeout: 6), "the bars hide by themselves")
        screenshot(app, "paper-nobars")
        // Without the bars the failure is the compact pill (both forms carry `translation_retry`
        // and overlap while the bars animate: the container first).
        XCTAssertTrue(element(app, "translation_error_pill").isThere(within: 5), "the failure's pill")
        screenshot(app, "translation-error-pill")
        tapText(app)
        XCTAssertTrue(back(app).isThere(within: 2), "a tap shows the bars")
        tapText(app)
        XCTAssertTrue(waitForAbsence(back(app), timeout: 2), "a tap hides the bars")
        Thread.sleep(forTimeInterval: 1)
        XCTAssertFalse(back(app).exists, "one tap toggles once: the bars stay hidden")

        // A slow drag's travel over measured rows (the finger's, less the touch slop): the yardstick
        // for the drags back after the far jump (4c).
        let (calibration, calibrationTop) = paragraphNearMiddle(app)
        dragText(app, by: -200, hold: true)
        let dragTravel = calibrationTop - element(app, calibration).frame.minY
        XCTAssertGreaterThan(dragTravel, 150, "a slow drag moves the text")

        // 2. Six swipes, then the place P; Home, background, terminate, relaunch: P again.
        for _ in 0..<6 { app.swipeUp() }
        let p = settledPosition(app)
        XCTAssertNotEqual(p, Place(0, 0, 0), "six swipes leave the start")
        sendToBackgroundAndTerminate(app)
        app = launch([])
        waitForCards(app, [novel, shortBook, fb2Book])
        open(app, novel)
        let restored = settledPosition(app)
        XCTAssertTrue(restored.samePlace(p), "relaunch: \(restored) is not \(p)")
        assertOnTop(app, restored, "relaunch")

        // 2b. A drag forward and Home at once, with XCUITest's idle wait off (inside the 300 ms report
        // delay): the place the drag reached is saved, not P. The system reports the app in the
        // background only ~1.2 s after Home, so the list's own delayed report may also have landed by
        // the kill: this step cannot tell the flush from it (the unit tests pin `flushPosition`).
        withoutIdleWait {
            dragText(app, by: -220, hold: false)
            XCUIDevice.shared.press(.home)
        }
        sendToBackgroundAndTerminate(app, homePressed: true)
        app = launch([])
        waitForCards(app, [novel, shortBook, fb2Book])
        open(app, novel)
        let dragged = settledPosition(app)
        XCTAssertGreaterThan(dragged, p, "after Home and a kill, the reopened place is the one the drag reached, not P")

        // 3. Rotation there and back: the same paragraph on top.
        rotate(app, to: .landscapeLeft)
        _ = settledPosition(app)
        rotate(app, to: .portrait)
        let rotated = settledPosition(app)
        XCTAssertTrue(rotated.sameParagraph(dragged), "after rotation \(rotated), before \(dragged)")
        assertOnTop(app, rotated, "after rotation")

        // 4. Chapters → row 3: its masthead on top, CH 3 OF n.
        showBars(app)
        app.buttons["reader:chaptersButton"].tap()
        let row3 = app.buttons["reader:chapterRow:2"]
        XCTAssertTrue(row3.isThere(within: 5))
        screenshot(app, "chapters")
        row3.tap()
        XCTAssertEqual(settledPosition(app), Place(2, 0, 0))
        let masthead3 = element(app, "masthead_2")
        XCTAssertTrue(masthead3.isThere(within: 5))
        XCTAssertTrue(onScreen(app, masthead3))
        XCTAssertLessThanOrEqual(masthead3.frame.minY, topOfList(app) + 1, "the masthead is on top")
        XCTAssertFalse(onScreenBelowTop(app, element(app, "original_1_7")), "nothing of chapter 2 shows below the top")
        showBars(app)
        XCTAssertTrue(app.staticTexts["CH 3 OF \(novelChapters)"].exists)

        // 4b. A far jump (Chapters → chapter 21); the sheet reopens scrolled to it.
        app.buttons["reader:chaptersButton"].tap()
        let row21 = app.buttons["reader:chapterRow:20"]
        if !row21.isThere(within: 3) || !row21.isHittable {
            for _ in 0..<10 where !(row21.exists && row21.isHittable) { app.swipeUp() }
        }
        row21.tap()
        XCTAssertEqual(settledPosition(app), Place(20, 0, 0))
        showBars(app)
        app.buttons["reader:chaptersButton"].tap()
        XCTAssertTrue(row21.isThere(within: 5))
        XCTAssertTrue(row21.isHittable, "the Chapters sheet opens at the current chapter")
        XCTAssertFalse(app.buttons["reader:chapterRow:0"].isHittable, "… not at the first")
        row21.tap()
        XCTAssertEqual(settledPosition(app), Place(20, 0, 0))

        // 4c. Back up through rows not measured yet (they come in at the 160 pt estimate): slow drags
        // move the text exactly with the finger; flings move the place only backwards.
        var last = settledPosition(app)
        for step in 0..<4 {
            let (anchor, before) = paragraphNearMiddle(app)
            dragText(app, by: 200, hold: true)
            let after = element(app, anchor).frame.minY
            // ±10 pt: the simulator's drags vary by a few points (179–183.5 pt on the iPad); a row
            // measured above the top without compensation moves the text by its change of height
            // (118 pt for a short paragraph at the 160 pt estimate).
            print("UITests.dragBack \(step): \(anchor) moved \(after - before) pt (yardstick \(dragTravel))")
            XCTAssertEqual(after - before, dragTravel, accuracy: 10,
                           "slow drag \(step): no text jump — \(anchor) moved \(after - before) pt, the same drag over measured rows \(dragTravel) pt")
            let now = settledPosition(app)
            XCTAssertLessThan(now, last, "slow drag \(step) went back")
            last = now
        }
        for step in 0..<3 {
            app.swipeDown(velocity: .fast)
            let now = settledPosition(app)
            XCTAssertLessThan(now, last, "fling \(step) went back: \(now) after \(last)")
            XCTAssertLessThanOrEqual(paragraphOrdinal(last) - paragraphOrdinal(now), 40, "fling \(step) skipped too far")
            last = now
        }

        // 8, the fling half (here, where the list has room to fling back). The bars hidden, a fast
        // fling back, then a tap while it still moves: the tap stops it and leaves the bars alone.
        hideBars(app)
        flingAndCatch(app)

        // 5. Display → Night, the largest font size: the same paragraph on top.
        let beforeLook = settledPosition(app)
        showBars(app)
        app.buttons["reader:displaySettingsButton"].tap()
        let night = app.buttons["theme_NIGHT"]
        XCTAssertTrue(night.isThere(within: 5))
        screenshot(app, "display")
        night.tap()
        let size = app.sliders["font_size_slider"]
        scrollDisplaySheet(app, until: size)
        XCTAssertTrue(size.isThere(within: 5))
        // A continuous slider: adjust(1) stops a hair short (29.9…); the thumb, now at the end, is
        // then dragged past it (the thumb's centre sits a little inside the track's end, so the
        // press point steps inwards until one catches it).
        size.adjust(toNormalizedSliderPosition: 1)
        for dx in [0.98, 0.96, 0.94, 0.92] where size.value as? String != "30sp" {
            size.coordinate(withNormalizedOffset: CGVector(dx: dx, dy: 0.5))
                .press(forDuration: 0.3, thenDragTo: size.coordinate(withNormalizedOffset: CGVector(dx: 1.5, dy: 0.5)))
        }
        XCTAssertEqual(size.value as? String, "30sp")
        closeSheet(app)
        let afterLook = settledPosition(app)
        XCTAssertTrue(afterLook.sameParagraph(beforeLook), "after Night + 30: \(afterLook), before \(beforeLook)")
        assertOnTop(app, afterLook, "after Night + 30")
        screenshot(app, "night")
        // One column from here on, as steps 5b–8 were measured (`testTranslation` has the two columns):
        // at 30sp two columns of original and placeholders make every book about twice as tall, and the
        // short book took 32 swipes to its end instead of about half that (the run grew by ~2 minutes).
        setSwitch(app, "show_translation_switch", "Show translation", on: false)

        // 5b. Back right after a drag (idle wait off, inside the 300 ms report delay): the Library has
        // the place the drag reached — the "Continue reading" card's excerpt is the paragraph the drag
        // brought to the top, not the one before it (the leave order). The pop animation outlasts the
        // 300 ms, so the delayed report alone would also get there: the flush on leaving is pinned by
        // the unit tests, not here.
        let (expectedExcerpt, beforeLeave) = dragIntoNextParagraphAndLeave(app)
        let continueCard = element(app, "continue_reading_card")
        XCTAssertTrue(continueCard.isThere(within: 10))
        let excerpt = continueCard.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", String(expectedExcerpt.prefix(40))))
        XCTAssertTrue(excerpt.firstMatch.isThere(within: 5),
                      "the card shows the paragraph after \(beforeLeave): \(continueCard.staticTexts.allElementsBoundByIndex.map(\.label))")

        // 6. A short book to its end: 100 %; its card finished; en-novel's card above 0 %.
        open(app, shortBook)
        var end = position(app)
        for _ in 0..<60 {
            app.swipeUp(velocity: .fast)
            let now = settledPosition(app)
            if now == end { break }
            end = now
        }
        showBars(app)
        XCTAssertEqual(element(app, "footer_percent").label, "100%", "the end of the book")
        back(app).tap()
        // The Library's cards are in the tree under the reader: their labels are waited for.
        let finished = card(app, shortBook)
        XCTAssertTrue(finished.isThere(within: 10))
        XCTAssertTrue(waitUntil(timeout: 5) { finished.label.hasSuffix(", Finished") }, finished.label)
        XCTAssertGreaterThan(percentValue(card(app, novel).label), 0, card(app, novel).label)

        // 7. full-features.fb2: chapter 2 has a picture row between its paragraphs 1 and 2; off: none;
        // on: back, the same paragraph on top.
        open(app, fb2Book)
        // One column (off since step 5), as this step was measured: two columns make chapter 2 tall
        // enough for its masthead to reach the top, and the clamped jump is what this step is about.
        _ = settledPosition(app) // the book is laid out: a divider would be there by now
        XCTAssertFalse(element(app, "split_divider").exists, "one column")
        showBars(app)
        app.buttons["reader:chaptersButton"].tap()
        app.buttons["reader:chapterRow:1"].tap()
        // Chapter 2 is the book's end: at 30sp its masthead cannot reach the top. Inside the jump's
        // 10 s hold, the place reported is already the paragraph on top (chapter 1's), not the target.
        let beforeToggle = settledPosition(app)
        print("UITests.lastChapterJump: reported \(beforeToggle)")
        XCTAssertEqual(beforeToggle.chapter, 0, "the list is clamped at the book's end: chapter 1's text is on top")
        assertOnTop(app, beforeToggle, "after the jump to the last chapter")
        showBars(app)
        XCTAssertTrue(app.staticTexts["CH 1 OF 2"].exists, "the footer names the chapter on top")
        // The picture row itself is hidden from accessibility (its `illustration` id is not in the
        // tree): it is measured as the space it takes between the two paragraphs.
        let withPicture = pictureGap(app)
        setIllustrations(app, on: false)
        let withoutPicture = pictureGap(app)
        let whileOff = settledPosition(app)
        assertOnTop(app, whileOff, "illustrations off")
        XCTAssertGreaterThanOrEqual(withPicture - withoutPicture, 33 - 1, "a picture row (1 pt + 2 × 16 pt) is there, then gone")
        setIllustrations(app, on: true)
        XCTAssertEqual(pictureGap(app), withPicture, accuracy: 1, "the picture row is back")
        let afterToggle = settledPosition(app)
        print("UITests.illustrations: before \(beforeToggle), off \(whileOff), on \(afterToggle); gap \(withPicture) → \(withoutPicture)")
        XCTAssertTrue(whileOff.sameParagraph(beforeToggle), "illustrations off: \(whileOff), before \(beforeToggle)")
        XCTAssertTrue(afterToggle.sameParagraph(beforeToggle), "illustrations off and on: \(afterToggle), before \(beforeToggle)")
        assertOnTop(app, afterToggle, "illustrations off and on")

        // 8. A tap shows the bars, a tap hides them (the fling half is after 4c).
        hideBars(app)
        tapText(app)
        XCTAssertTrue(back(app).isThere(within: 2), "a tap shows the bars")
        tapText(app)
        XCTAssertTrue(waitForAbsence(back(app), timeout: 2), "a tap hides them again")
        Thread.sleep(forTimeInterval: 1)
        XCTAssertFalse(back(app).exists, "one toggle")

        // The Settings "Reading" section.
        showBars(app)
        back(app).tap()
        app.buttons["Settings"].firstMatch.tap()
        XCTAssertTrue(app.buttons["theme_NIGHT"].isThere(within: 5))
        screenshot(app, "settings")
    }

    // MARK: - Helpers

    private func onScreenBelowTop(_ app: XCUIApplication, _ element: XCUIElement) -> Bool {
        onScreen(app, element) && element.frame.maxY > topOfList(app) + 1
    }

    /// The id of a paragraph whose top is in the middle third of the window, and that top.
    private func paragraphNearMiddle(_ app: XCUIApplication) -> (String, CGFloat) {
        let window = app.windows.firstMatch.frame
        let paragraphs = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'original_'"))
        for paragraph in paragraphs.allElementsBoundByIndex {
            let y = paragraph.frame.minY
            if y > window.minY + window.height / 3, y < window.minY + window.height * 2 / 3 {
                return (paragraph.identifier, y)
            }
        }
        // A tall paragraph covers the middle: the one whose top is lowest above it.
        let above = paragraphs.allElementsBoundByIndex.filter { $0.frame.minY <= window.midY }.max { $0.frame.minY < $1.frame.minY }
        guard let above else {
            XCTFail("no paragraph near the middle")
            return ("", 0)
        }
        return (above.identifier, above.frame.minY)
    }

    /// full-features.fb2, chapter 2: the space between its paragraphs 1 and 2 (where the picture row is).
    private func pictureGap(_ app: XCUIApplication) -> CGFloat {
        let first = element(app, "original_1_0")
        let second = element(app, "original_1_1")
        XCTAssertTrue(first.isThere(within: 5) && second.isThere(within: 5), "chapter 2's paragraphs")
        return second.frame.minY - first.frame.maxY
    }

    private func percentValue(_ text: String) -> Int {
        guard let match = text.firstMatch(of: /(\d+)%/), let value = Int(match.1) else {
            XCTFail("no percentage in \(text)")
            return -1
        }
        return value
    }

    private func setIllustrations(_ app: XCUIApplication, on: Bool) {
        setSwitch(app, "show_illustrations_switch", "Show illustrations", on: on)
    }

    /// A fast fling back and a tap while it still runs: the tap stops it and leaves the hidden bars
    /// alone. That the tap landed on a moving list is read from the rows' tops, in snapshots around it:
    /// they still moved fast just before the tap, and right after it they are where they stay (a fling
    /// nobody caught runs on; a tap on a list already at rest shows the bars). The stroke is the long fast
    /// one of `assertTranslationsStillArrive`, backwards: `swipeDown(velocity: .fast)` had slowed to
    /// 450 pt/s when the snapshots were slow.
    private func flingAndCatch(_ app: XCUIApplication) {
        var earlier: [String: CGFloat] = [:], before = earlier, after = earlier
        var readEarlier = Date(), readBefore = readEarlier, tapped = readEarlier
        let window = app.windows.firstMatch
        let start = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15))
        let end = window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85))
        withoutIdleWait {
            start.press(forDuration: 0.05, thenDragTo: end,
                        withVelocity: XCUIGestureVelocity(rawValue: 5000), thenHoldForDuration: 0)
            earlier = rowTops(app)
            readEarlier = Date()
            before = rowTops(app)
            readBefore = Date()
            tapText(app)
            tapped = Date()
            after = rowTops(app)
        }
        // No row in both snapshots: the list moved by more than a screen between them. No row at all in
        // one of them (a failed snapshot) shows no movement.
        let moved = earlier.isEmpty || before.isEmpty ? 0 : travel(from: earlier, to: before) ?? .infinity
        let speed = moved / readBefore.timeIntervalSince(readEarlier)
        XCTAssertGreaterThan(speed, 200, "the list still moved just before the tap")
        XCTAssertLessThan(tapped.timeIntervalSince(readBefore), 1, "the tap came soon after the speed was read")
        // Looked at within the 3.5 s that bars shown by the tap would stay.
        Thread.sleep(forTimeInterval: 1)
        XCTAssertFalse(back(app).exists, "a tap that stops a fling does not show the bars")
        XCTAssertLessThan(Date().timeIntervalSince(readBefore), 3, "precondition: looked at the bars in time")
        _ = settledPosition(app)
        let ranOn = travel(from: after, to: rowTops(app)) ?? .infinity
        print(String(format: "UITests.flingAndCatch: %.0f pt/s just before the tap, the tap done %.0f ms later, ran on %.1f pt after it",
                     speed, tapped.timeIntervalSince(readBefore) * 1000, ranOn))
        XCTAssertLessThanOrEqual(ranOn, 1, "the tap stopped the list: it ran on by \(ranOn) pt")
    }

    /// How far the rows in both `from` and `to` moved (the farthest); nil when they share none.
    private func travel(from: [String: CGFloat], to: [String: CGFloat]) -> CGFloat? {
        from.compactMap { id, top in to[id].map { abs($0 - top) } }.max()
    }

    /// Brings the end of the paragraph on top near the top edge (slow drags that rest before they
    /// lift), then, with the bars just shown, drags it off the top and taps Back at once. Returns the
    /// text of the paragraph the last drag brought to the top, and the place before it.
    private func dragIntoNextParagraphAndLeave(_ app: XCUIApplication) -> (String, Place) {
        let height = app.windows.firstMatch.frame.height
        var place = settledPosition(app)
        var bottom = element(app, "original_\(place.chapter)_\(place.paragraph)").frame.maxY - topOfList(app)
        for _ in 0..<20 where bottom > height * 0.4 {
            dragText(app, by: -height * 0.3, hold: true)
            place = settledPosition(app)
            bottom = element(app, "original_\(place.chapter)_\(place.paragraph)").frame.maxY - topOfList(app)
        }
        let next = place.paragraph + 1 < Self.novelChapterSizes[place.chapter] ? (place.chapter, place.paragraph + 1) : (place.chapter + 1, 0)
        let nextText = element(app, "original_\(next.0)_\(next.1)")
        XCTAssertTrue(nextText.isThere(within: 5), "the next paragraph is laid out")
        let expected = nextText.label
        showBars(app)
        let backButton = back(app).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        withoutIdleWait {
            dragText(app, by: -(bottom + 40), hold: false)
            backButton.tap()
        }
        return (expected, place)
    }

    /// Runs `body` without XCUITest's wait for the app to go idle before each event, so an event can
    /// land while a scroll still moves or inside the list's 300 ms report delay (XCUITest otherwise
    /// waits until a fling has ended). Swaps the runner's private quiescence wait for a no-op for the
    /// length of `body`; if the runner has no such method, `body` runs with the wait and the
    /// assertions that depend on the timing fail — they never pass by accident.
    private func withoutIdleWait(_ body: () -> Void) {
        guard let process = NSClassFromString("XCUIApplicationProcess") else { return body() }
        let one: @convention(block) (AnyObject, Bool) -> Void = { _, _ in }
        let two: @convention(block) (AnyObject, Bool, Bool) -> Void = { _, _, _ in }
        var swapped: [(Method, IMP)] = []
        for (name, block) in [("waitForQuiescenceIncludingAnimationsIdle:", one as Any),
                              ("waitForQuiescenceIncludingAnimationsIdle:isPreEvent:", two as Any)] {
            guard let method = class_getInstanceMethod(process, NSSelectorFromString(name)) else { continue }
            swapped.append((method, method_setImplementation(method, imp_implementationWithBlock(block))))
        }
        // Put back after `body`, and again at teardown: a failure that stops the test inside `body`
        // (`continueAfterFailure = false`) may skip the `defer`.
        let restore = { for (method, original) in swapped { method_setImplementation(method, original) } }
        addTeardownBlock { @MainActor in restore() }
        defer { restore() }
        body()
    }
}

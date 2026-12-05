import ObjectiveC
import XCTest

/// The reader end to end on a simulator (XCTest: UI tests cannot run under Swift Testing). Fresh
/// data (`-debugFreshData`); `en-novel.epub` (22 chapters, the fixture with the most),
/// `short-novel.epub` (one chapter, longer than a screen: `image-chapter.epub`'s picture is 1×1 and
/// its three paragraphs fit one screen, so it never reaches the end-of-book state) and
/// `full-features.fb2` (one picture) are imported by `-debugImport`. Run on "iPhone 17" and
/// "iPad Pro 11-inch (M5)".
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
final class ReaderSmokeUITests: XCTestCase {
    private let novel = "The River Crossing" // en-novel.epub: chapters of 42, 8, 60, then 19 × 8 paragraphs
    private let novelChapters = 22
    private let shortBook = "A Short Crossing" // short-novel.epub
    private let fb2Book = "The Complete Letters" // full-features.fb2: a picture before chapter 2's paragraph 2

    override func setUp() {
        continueAfterFailure = false
    }

    func testReader() {
        XCUIDevice.shared.orientation = .portrait
        addTeardownBlock { @MainActor in XCUIDevice.shared.orientation = .portrait }
        var app = launch(["-debugFreshData", "-debugImport", books("en-novel.epub", "short-novel.epub", "full-features.fb2")])
        waitForCards(app, [novel, shortBook, fb2Book])

        // 1. A book never read opens at its top: the first masthead on screen, CH 1 OF n, 0 %.
        open(app, novel)
        XCTAssertEqual(position(app), Place(0, 0, 0), "a book never read opens at its start")
        let firstMasthead = element(app, "masthead_0")
        XCTAssertTrue(firstMasthead.waitForExistence(timeout: 5))
        XCTAssertTrue(onScreen(app, firstMasthead), "the first masthead is on screen")
        XCTAssertEqual(firstMasthead.label, "Chapter 1, Chapter 1 — The Ferry")
        showBars(app)
        XCTAssertTrue(app.staticTexts["CH 1 OF \(novelChapters)"].exists)
        XCTAssertEqual(element(app, "footer_percent").label, "0%")
        screenshot(app, "paper-bars")

        // 8, first half. The bars hide by themselves 3.5 s after they show; then one tap shows them
        // and the next (well inside the 3.5 s) hides them, and they stay hidden: one toggle per tap.
        XCTAssertTrue(waitForAbsence(back(app), timeout: 6), "the bars hide by themselves")
        screenshot(app, "paper-nobars")
        tapText(app)
        XCTAssertTrue(back(app).waitForExistence(timeout: 2), "a tap shows the bars")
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
        XCUIDevice.shared.orientation = .landscapeLeft
        _ = settledPosition(app)
        XCUIDevice.shared.orientation = .portrait
        let rotated = settledPosition(app)
        XCTAssertTrue(rotated.sameParagraph(dragged), "after rotation \(rotated), before \(dragged)")
        assertOnTop(app, rotated, "after rotation")

        // 4. Chapters → row 3: its masthead on top, CH 3 OF n.
        showBars(app)
        app.buttons["reader:chaptersButton"].tap()
        let row3 = app.buttons["reader:chapterRow:2"]
        XCTAssertTrue(row3.waitForExistence(timeout: 5))
        screenshot(app, "chapters")
        row3.tap()
        XCTAssertEqual(settledPosition(app), Place(2, 0, 0))
        let masthead3 = element(app, "masthead_2")
        XCTAssertTrue(masthead3.waitForExistence(timeout: 5))
        XCTAssertTrue(onScreen(app, masthead3))
        XCTAssertLessThanOrEqual(masthead3.frame.minY, topOfList(app) + 1, "the masthead is on top")
        XCTAssertFalse(onScreenBelowTop(app, element(app, "original_1_7")), "nothing of chapter 2 shows below the top")
        showBars(app)
        XCTAssertTrue(app.staticTexts["CH 3 OF \(novelChapters)"].exists)

        // 4b. A far jump (Chapters → chapter 21); the sheet reopens scrolled to it.
        app.buttons["reader:chaptersButton"].tap()
        let row21 = app.buttons["reader:chapterRow:20"]
        if !row21.waitForExistence(timeout: 3) || !row21.isHittable {
            for _ in 0..<10 where !(row21.exists && row21.isHittable) { app.swipeUp() }
        }
        row21.tap()
        XCTAssertEqual(settledPosition(app), Place(20, 0, 0))
        showBars(app)
        app.buttons["reader:chaptersButton"].tap()
        XCTAssertTrue(row21.waitForExistence(timeout: 5))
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
            print("ReaderSmokeUITests.dragBack \(step): \(anchor) moved \(after - before) pt (yardstick \(dragTravel))")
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
        Thread.sleep(forTimeInterval: 1)
        XCTAssertFalse(back(app).exists, "a tap that stops a fling does not show the bars")

        // 5. Display → Night, the largest font size: the same paragraph on top.
        let beforeLook = settledPosition(app)
        showBars(app)
        app.buttons["reader:displaySettingsButton"].tap()
        let night = app.buttons["theme_NIGHT"]
        XCTAssertTrue(night.waitForExistence(timeout: 5))
        screenshot(app, "display")
        night.tap()
        let size = app.sliders["font_size_slider"]
        scrollDisplaySheet(app, until: size)
        XCTAssertTrue(size.waitForExistence(timeout: 5))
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

        // 5b. Back right after a drag (idle wait off, inside the 300 ms report delay): the Library has
        // the place the drag reached — the "Continue reading" card's excerpt is the paragraph the drag
        // brought to the top, not the one before it (the leave order). The pop animation outlasts the
        // 300 ms, so the delayed report alone would also get there: the flush on leaving is pinned by
        // the unit tests, not here.
        let (expectedExcerpt, beforeLeave) = dragIntoNextParagraphAndLeave(app)
        let continueCard = element(app, "continue_reading_card")
        XCTAssertTrue(continueCard.waitForExistence(timeout: 10))
        let excerpt = continueCard.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", String(expectedExcerpt.prefix(40))))
        XCTAssertTrue(excerpt.firstMatch.waitForExistence(timeout: 5),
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
        XCTAssertTrue(card(app, shortBook).waitForExistence(timeout: 10))
        XCTAssertTrue(card(app, shortBook).label.hasSuffix(", Finished"), card(app, shortBook).label)
        XCTAssertGreaterThan(percentValue(card(app, novel).label), 0, card(app, novel).label)

        // 7. full-features.fb2: chapter 2 has a picture row between its paragraphs 1 and 2; off: none;
        // on: back, the same paragraph on top.
        open(app, fb2Book)
        // One column, as this step was measured: two columns make chapter 2 tall enough for its
        // masthead to reach the top, and the clamped jump is what this step is about.
        setSwitch(app, "show_translation_switch", "Show translation", on: false)
        showBars(app)
        app.buttons["reader:chaptersButton"].tap()
        app.buttons["reader:chapterRow:1"].tap()
        // Chapter 2 is the book's end: at 30sp its masthead cannot reach the top. Inside the jump's
        // 10 s hold, the place reported is already the paragraph on top (chapter 1's), not the target.
        let beforeToggle = settledPosition(app)
        print("ReaderSmokeUITests.lastChapterJump: reported \(beforeToggle)")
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
        print("ReaderSmokeUITests.illustrations: before \(beforeToggle), off \(whileOff), on \(afterToggle); gap \(withPicture) → \(withoutPicture)")
        XCTAssertTrue(whileOff.sameParagraph(beforeToggle), "illustrations off: \(whileOff), before \(beforeToggle)")
        XCTAssertTrue(afterToggle.sameParagraph(beforeToggle), "illustrations off and on: \(afterToggle), before \(beforeToggle)")
        assertOnTop(app, afterToggle, "illustrations off and on")

        // 8. A tap shows the bars, a tap hides them (the fling half is after 4c).
        hideBars(app)
        tapText(app)
        XCTAssertTrue(back(app).waitForExistence(timeout: 2), "a tap shows the bars")
        tapText(app)
        XCTAssertTrue(waitForAbsence(back(app), timeout: 2), "a tap hides them again")
        Thread.sleep(forTimeInterval: 1)
        XCTAssertFalse(back(app).exists, "one toggle")

        // The Settings "Reading" section.
        showBars(app)
        back(app).tap()
        app.buttons["Settings"].firstMatch.tap()
        XCTAssertTrue(app.buttons["theme_NIGHT"].waitForExistence(timeout: 5))
        screenshot(app, "settings")
    }

    // MARK: - Place

    /// A Reading position as the probe shows it, ordered as in the book.
    struct Place: Equatable, Comparable, CustomStringConvertible {
        let chapter: Int, paragraph: Int, offset: Int

        init(_ chapter: Int, _ paragraph: Int, _ offset: Int) {
            self.chapter = chapter
            self.paragraph = paragraph
            self.offset = offset
        }

        init?(_ text: String) {
            let parts = text.split(separator: ":").compactMap { Int($0) }
            guard parts.count == 3 else { return nil }
            self.init(parts[0], parts[1], parts[2])
        }

        static func < (a: Place, b: Place) -> Bool {
            (a.chapter, a.paragraph, a.offset) < (b.chapter, b.paragraph, b.offset)
        }

        func sameParagraph(_ other: Place) -> Bool { chapter == other.chapter && paragraph == other.paragraph }
        func samePlace(_ other: Place) -> Bool { sameParagraph(other) && abs(offset - other.offset) <= 1 }
        var description: String { "\(chapter):\(paragraph):\(offset)" }
    }

    /// en-novel's paragraphs before chapter `c`, plus `p`.
    private func paragraphOrdinal(_ place: Place) -> Int {
        let sizes = [42, 8, 60] + Array(repeating: 8, count: 19)
        return sizes.prefix(place.chapter).reduce(0, +) + place.paragraph
    }

    private func probe(_ app: XCUIApplication) -> XCUIElement { element(app, "reader_position") }

    private func position(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) -> Place {
        let probe = probe(app)
        XCTAssertTrue(probe.waitForExistence(timeout: 10), "reader_position", file: file, line: line)
        guard let value = probe.value as? String, let place = Place(value) else {
            XCTFail("reader_position reads \(String(describing: probe.value))", file: file, line: line)
            return Place(-1, -1, -1)
        }
        return place
    }

    /// The reported place once it has not changed for a second (scrolling and the 300 ms report
    /// delay are over).
    private func settledPosition(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) -> Place {
        var last = position(app, file: file, line: line)
        var since = Date()
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            Thread.sleep(forTimeInterval: 0.25)
            let now = position(app, file: file, line: line)
            if now != last {
                last = now
                since = Date()
            } else if Date().timeIntervalSince(since) >= 1 {
                return now
            }
        }
        XCTFail("the place did not settle: \(last)", file: file, line: line)
        return last
    }

    // MARK: - Gestures

    private func center(_ app: XCUIApplication) -> XCUICoordinate {
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    }

    private func tapText(_ app: XCUIApplication) { center(app).tap() }

    /// A drag of the text by `dy` points (negative: forward). With `hold`, the finger rests before it
    /// lifts, so the list does not fling.
    private func dragText(_ app: XCUIApplication, by dy: CGFloat, hold: Bool) {
        let start = center(app).withOffset(CGVector(dx: 0, dy: -dy / 2))
        // 300 pt/s after a 0.5 s press: the text follows the finger, less the 10 pt touch slop, every
        // time (a faster or shorter press sometimes travels farther in the simulator).
        start.press(
            forDuration: 0.5, thenDragTo: start.withOffset(CGVector(dx: 0, dy: dy)),
            withVelocity: XCUIGestureVelocity(rawValue: 300), thenHoldForDuration: hold ? 0.5 : 0)
    }

    /// A fast fling back untouched, then the same fling with a tap at once: the tap only stops it.
    /// Checks the tap did land on a moving list: the caught fling went less far than the free one.
    private func flingAndCatch(_ app: XCUIApplication) {
        let start = settledPosition(app)
        app.swipeDown(velocity: .fast)
        let free = settledPosition(app)
        let freeDistance = paragraphOrdinal(start) - paragraphOrdinal(free)
        XCTAssertGreaterThan(freeDistance, 2, "an untouched fling goes back several paragraphs: \(start) → \(free)")
        withoutIdleWait {
            app.swipeDown(velocity: .fast)
            tapText(app)
        }
        let caught = settledPosition(app)
        let caughtDistance = paragraphOrdinal(free) - paragraphOrdinal(caught)
        print("ReaderSmokeUITests.flingAndCatch: \(start) → free \(free) (\(freeDistance) paragraphs) → caught \(caught) (\(caughtDistance))")
        XCTAssertLessThan(caughtDistance, freeDistance, "the tap landed while the list still moved, and stopped it")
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
        let sizes = [42, 8, 60] + Array(repeating: 8, count: 19)
        let next = place.paragraph + 1 < sizes[place.chapter] ? (place.chapter, place.paragraph + 1) : (place.chapter + 1, 0)
        let nextText = element(app, "original_\(next.0)_\(next.1)")
        XCTAssertTrue(nextText.waitForExistence(timeout: 5), "the next paragraph is laid out")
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

    // MARK: - Bars and sheets

    private func back(_ app: XCUIApplication) -> XCUIElement { app.buttons["reader:backButton"] }

    /// Shows the bars by a tap, so the next 3.5 s are theirs (bars already shown are hidden first:
    /// they might hide by themselves any moment).
    private func showBars(_ app: XCUIApplication) {
        hideBars(app)
        tapText(app)
        XCTAssertTrue(back(app).waitForExistence(timeout: 3), "a tap shows the bars")
    }

    private func hideBars(_ app: XCUIApplication) {
        if !back(app).exists { return }
        tapText(app)
        // 5 s: should they have hidden by themselves just before the tap, it showed them for 3.5 s.
        XCTAssertTrue(waitForAbsence(back(app), timeout: 5), "a tap hides the bars")
    }

    private func closeSheet(_ app: XCUIApplication) {
        // Drag the sheet down by its title (from the large detent it may take two).
        let bottom = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 1))
        for _ in 0..<3 where app.buttons["theme_NIGHT"].exists {
            let title = app.staticTexts["Display"].firstMatch
            guard title.exists else { break }
            title.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.1, thenDragTo: bottom)
            _ = waitForAbsence(app.buttons["theme_NIGHT"], timeout: 2)
        }
        XCTAssertTrue(waitForAbsence(app.buttons["theme_NIGHT"], timeout: 5), "the sheet closed")
    }

    /// Scrolls the Display sheet by its own scroll view (never by a control, which scrolls away) until
    /// `control` is hittable and well clear of the screen's bottom edge. The first swipe may lift the
    /// sheet to its large detent; a swipe at the end of the content moves nothing.
    private func scrollDisplaySheet(_ app: XCUIApplication, until control: XCUIElement) {
        let sheet = app.scrollViews.containing(.button, identifier: "theme_NIGHT").firstMatch
        XCTAssertTrue(sheet.waitForExistence(timeout: 5), "the Display sheet's scroll view")
        let screen = app.windows.firstMatch.frame
        for _ in 0..<8 where !(control.exists && control.isHittable) || control.frame.maxY > screen.maxY - 120 {
            sheet.swipeUp(velocity: .slow)
        }
    }

    private func setIllustrations(_ app: XCUIApplication, on: Bool) {
        setSwitch(app, "show_illustrations_switch", "Show illustrations", on: on)
    }

    /// Sets the Display sheet's switch `id` (labelled `name`) on or off.
    private func setSwitch(_ app: XCUIApplication, _ id: String, _ name: String, on: Bool) {
        showBars(app)
        app.buttons["reader:displaySettingsButton"].tap()
        let toggle = app.switches[id]
        XCTAssertTrue(app.buttons["theme_NIGHT"].waitForExistence(timeout: 5))
        scrollDisplaySheet(app, until: toggle)
        XCTAssertTrue(toggle.isHittable)
        if (toggle.value as? String == "1") != on {
            // The switch sits at the row's trailing edge.
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        }
        let set = expectation(for: NSPredicate(format: "value == %@", on ? "1" : "0"), evaluatedWith: toggle)
        XCTAssertEqual(XCTWaiter().wait(for: [set], timeout: 3), .completed, "\(name) \(on ? "on" : "off")")
        closeSheet(app)
        _ = settledPosition(app)
    }

    // MARK: - Elements

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id]
    }

    private func onScreen(_ app: XCUIApplication, _ element: XCUIElement) -> Bool {
        element.exists && app.windows.firstMatch.frame.intersects(element.frame)
    }

    private func onScreenBelowTop(_ app: XCUIApplication, _ element: XCUIElement) -> Bool {
        onScreen(app, element) && element.frame.maxY > topOfList(app) + 1
    }

    /// The list's top edge: the window's safe-area top (the list fills the safe area). Read from
    /// the window's status bar height through the probe, which sits at the list's top-left corner.
    private func topOfList(_ app: XCUIApplication) -> CGFloat { probe(app).frame.minY }

    /// The screen agrees with the reported place: paragraph `place` is laid out with its row's top
    /// `place.offset` points above the list's top edge (the text view is `TextBlockView.inkOutset`,
    /// 4 pt, larger than its row's text on every side; ±1.5 pt for rounding).
    private func assertOnTop(
        _ app: XCUIApplication, _ place: Place, _ what: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        let text = element(app, "original_\(place.chapter)_\(place.paragraph)")
        guard text.waitForExistence(timeout: 5) else {
            return XCTFail("\(what): the probe says \(place), but that paragraph is not on screen", file: file, line: line)
        }
        let rowTop = text.frame.minY + 4
        let expected = topOfList(app) - CGFloat(place.offset)
        XCTAssertEqual(rowTop, expected, accuracy: 1.5,
                       "\(what): the probe says \(place), but that paragraph's top is at \(rowTop), not \(expected)",
                       file: file, line: line)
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
        XCTAssertTrue(first.waitForExistence(timeout: 5) && second.waitForExistence(timeout: 5), "chapter 2's paragraphs")
        return second.frame.minY - first.frame.maxY
    }

    private func waitForAbsence(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        let gone = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: element)
        return XCTWaiter().wait(for: [gone], timeout: timeout) == .completed
    }

    private func percentValue(_ text: String) -> Int {
        guard let match = text.firstMatch(of: /(\d+)%/), let value = Int(match.1) else {
            XCTFail("no percentage in \(text)")
            return -1
        }
        return value
    }

    // MARK: - App

    private func launch(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.terminate()
        // The app translates an open book now: every pack comes from a folder that does not exist, so a
        // download fails at once on the device and no test reaches the network (ruling R8).
        app.launchArguments = arguments + ["-debugPacks", "/var/empty/mirrolit-ui-test-no-packs"]
        app.launch()
        return app
    }

    /// Home, then (once the system reports the app in the background) the end of the process: what
    /// iOS does to a background app without notice. A kill before the app left the foreground would
    /// skip the flush on going to the background.
    private func sendToBackgroundAndTerminate(_ app: XCUIApplication, homePressed: Bool = false) {
        if !homePressed { XCUIDevice.shared.press(.home) }
        let started = Date()
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) || app.state == .runningBackgroundSuspended,
                      "the app went to the background")
        print("ReaderSmokeUITests.background: \(Int(Date().timeIntervalSince(started) * 1000)) ms after Home")
        app.terminate()
    }

    private func card(_ app: XCUIApplication, _ title: String) -> XCUIElement {
        app.buttons["book_card_\(title)"]
    }

    private func open(_ app: XCUIApplication, _ title: String) {
        let card = card(app, title)
        XCTAssertTrue(card.waitForExistence(timeout: 30), "no card for \(title)")
        card.tap()
        XCTAssertTrue(probe(app).waitForExistence(timeout: 30), "\(title) opens")
    }

    private func waitForCards(_ app: XCUIApplication, _ titles: [String]) {
        for title in titles {
            XCTAssertTrue(card(app, title).waitForExistence(timeout: 60), "no card for \(title)")
        }
        let loading = app.descendants(matching: .any)["library_loading"]
        XCTAssertTrue(waitForAbsence(loading, timeout: 60), "imports ended")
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

    /// Attaches a screenshot named `reader-<name>-<iphone|ipad>-<appearance>` and, when asked,
    /// writes it to the screenshot folder.
    private func screenshot(_ app: XCUIApplication, _ name: String) {
        let environment = ProcessInfo.processInfo.environment
        let device = UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
        let fullName = "reader-\(name)-\(device)-\(environment["MIRROLIT_APPEARANCE"] ?? "light")"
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

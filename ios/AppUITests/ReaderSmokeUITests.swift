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
    private let novel = "The River Crossing" // en-novel.epub
    /// en-novel.epub's paragraphs, chapter by chapter.
    private static let novelChapterSizes = [42, 8, 60] + Array(repeating: 8, count: 19)
    private var novelChapters: Int { Self.novelChapterSizes.count }
    private let shortBook = "A Short Crossing" // short-novel.epub
    /// short-novel.epub's last paragraph (one chapter of 30).
    private let shortBookLastParagraph = 29
    private let fb2Book = "The Complete Letters" // full-features.fb2: a picture before chapter 2's paragraph 2
    /// mixed-lang.epub: one English chapter with letters in German, French, Latin and Russian.
    private let mixedBook = "Letters in Many Tongues"
    /// fi-book.epub: Finnish, a language Offline HQ has no pack for.
    private let finnishBook = "Syksyn ilta Helsingissä"
    /// The packs folder of the tests without translation: it does not exist, so every pack download
    /// fails at once on the device and no test reaches the network (ruling R8).
    private static let noPacks = "/var/empty/mirrolit-ui-test-no-packs"
    /// A paragraph's translation column while its translation is awaited (the shimmer's label).
    private let awaited = "Translating"
    /// `testTranslators`' `-debugPackDelay`: a pack's download lasts at least this long.
    private static let packDelaySeconds = 5
    /// The same for `testTranslation`'s drags over awaited rows (step 3).
    private static let dragsPackDelaySeconds = 12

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

    /// The reader with translation, en→de through Offline HQ from the local packs folder
    /// (`TEST_RUNNER_BERGAMOT_PACKS=<repo>/ios/tools/bergamot/packs`, holding `ende` from
    /// `fetch-pack.sh en de`; skipped without it). The target is German from the launch
    /// (`-debugTarget de`, ruling P4: the default target has no local pack); the picker sets it again
    /// in step 6. Translations are read from `translation_<c>_<p>` (its label is the text, or
    /// "Translating" while awaited).
    func testTranslation() throws {
        guard let packs = ProcessInfo.processInfo.environment["BERGAMOT_PACKS"], !packs.isEmpty else {
            throw XCTSkip("testTranslation needs the en→de pack: TEST_RUNNER_BERGAMOT_PACKS=<repo>/ios/tools/bergamot/packs")
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: "\(packs)/ende/model.bin"), "no en→de pack in \(packs)")
        let pad = UIDevice.current.userInterfaceIdiom == .pad
        XCUIDevice.shared.orientation = .portrait
        addTeardownBlock { @MainActor in XCUIDevice.shared.orientation = .portrait }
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
        print("ReaderSmokeUITests.pill: \(pillLabels)")
        XCTAssertFalse(pillLabels.isEmpty, "the progress pill")
        XCTAssertTrue(waitUntil(timeout: 240) { firstTranslation.label != self.awaited }, "the first translation arrives")
        XCTAssertFalse(firstTranslation.label.isEmpty)
        XCTAssertNotEqual(firstTranslation.label, firstOriginal.label, "the translation is not the original")
        print("ReaderSmokeUITests.firstTranslation: \(firstTranslation.label)")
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
        print("ReaderSmokeUITests.restingFinger: awaited at the press \(awaitedAtPress), filled \(filledAfterLift), still awaited \(awaitedOnScreen(app))")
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
        print("ReaderSmokeUITests.translationDrag: \(dragsWhileAwaited) drags ran while translations were awaited")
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
        print("ReaderSmokeUITests.toggle: before \(beforeOff), off \(whileOff), on \(whileOn)")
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
        print("ReaderSmokeUITests.divider: \(ratioBefore ?? "nil") → \(ratioAfter ?? "nil"), rule \(ruleBefore) → \(divider.frame.midX), place \(afterScroll) → \(afterDivider)")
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

    /// The translators end to end (Plan 2C) with every engine but Offline HQ canned by
    /// `-debugTranslators`: the online engines answer "[<PROVIDER>] <text>" (401 to the key `bad`),
    /// System (Apple) "downloads" its languages where iOS's sheet would, and the keys live in the
    /// app's memory, never in the Keychain. Offline HQ is real, from the local en→de pack
    /// (`TEST_RUNNER_BERGAMOT_PACKS`, as `testTranslation`; skipped without it). The picker's rows are
    /// `translator_row_<raw value, lower case>`; a row's label holds its key line.
    func testTranslators() throws {
        guard let packs = ProcessInfo.processInfo.environment["BERGAMOT_PACKS"], !packs.isEmpty else {
            throw XCTSkip("testTranslators needs the en→de pack: TEST_RUNNER_BERGAMOT_PACKS=<repo>/ios/tools/bergamot/packs")
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: "\(packs)/ende/model.bin"), "no en→de pack in \(packs)")
        XCUIDevice.shared.orientation = .portrait
        addTeardownBlock { @MainActor in XCUIDevice.shared.orientation = .portrait }
        var app = launch(
            ["-debugFreshData", "-debugImport", books("en-novel.epub"), "-debugTarget", "de", "-debugTranslators",
             "-debugPackDelay", "\(Self.packDelaySeconds)"],
            packs: packs)
        waitForCards(app, [novel])

        // 1. Offline HQ translates the book. The place is then moved inside a paragraph, so that the
        // translations arriving below can keep it only through the list's anchor.
        open(app, novel)
        let first = element(app, "translation_0_0")
        XCTAssertTrue(waitUntil(timeout: 240) { first.exists && first.label != self.awaited }, "Offline HQ's translation shows")
        XCTAssertTrue(waitUntil(timeout: 120) { self.awaitedOnScreen(app).isEmpty }, "the first screen is translated")
        dragText(app, by: -200, hold: true)
        let top = settledPosition(app)
        XCTAssertGreaterThan(top.offset, 0, "the drag left the place inside a paragraph: \(top)")
        let topOriginal = element(app, "original_\(top.chapter)_\(top.paragraph)")
        let topTranslation = element(app, "translation_\(top.chapter)_\(top.paragraph)")
        XCTAssertTrue(waitUntil(timeout: 60) { topTranslation.exists && topTranslation.label != self.awaited },
                      "the paragraph on top is translated")
        let original = topOriginal.label
        let offlineText = topTranslation.label
        let topFrame = topOriginal.frame.minY
        XCTAssertFalse(offlineText.hasPrefix("["), "Offline HQ's own text: \(offlineText)")
        print("ReaderSmokeUITests.translators: top \(top), Offline HQ \(offlineText.prefix(60))")

        // The picker from the top bar: both sections, System listed, Offline HQ selected.
        openTranslatorPicker(app)
        XCTAssertTrue(app.staticTexts["FREE, NO SETUP"].exists, "the free section")
        XCTAssertTrue(app.staticTexts["ADVANCED (OWN API KEY)"].exists, "the advanced section")
        XCTAssertTrue(translatorRow(app, "system").exists, "System is listed (the double translates en→de)")
        XCTAssertTrue(translatorRow(app, "bergamot").isSelected, "Offline HQ is selected")
        XCTAssertFalse(translatorRow(app, "quick_translate").isSelected, "… and only it")
        screenshot(app, "translator-picker")

        // 2. Quick Translate: the picker closes by itself (d); the paragraph on top becomes the canned
        // text, and the place did not move.
        translatorRow(app, "quick_translate").tap()
        XCTAssertTrue(waitForAbsence(translatorRow(app, "quick_translate"), timeout: 5), "selecting closes the picker")
        XCTAssertTrue(waitUntil(timeout: 30) { topTranslation.label == "[QUICK_TRANSLATE] \(original)" },
                      "Quick Translate's text on top: \(topTranslation.label.prefix(80))")
        XCTAssertTrue(waitUntil(timeout: 30) { self.awaitedOnScreen(app).isEmpty }, "the screen is translated again")
        XCTAssertEqual(settledPosition(app), top, "the place did not move")
        XCTAssertEqual(topOriginal.frame.minY, topFrame, accuracy: 1, "the paragraph on top kept its top")

        // 3. DeepL without a key: the key sheet. The key `bad`: both sheets go (a), the persistent
        // failure. Switch translator → the pencil → `good-key:fx`: DeepL's text.
        openTranslatorPicker(app)
        translatorRow(app, "deepl").tap()
        let field = element(app, "api_key_field")
        XCTAssertTrue(field.isThere(within: 5), "a key provider without a key opens the key sheet")
        enterKeyAndSave(app, "bad")
        assertSheetsGone(app, "after Save")
        let invalid = "Invalid DeepL API key — tap Switch translator to update it"
        _ = waitForFailure(app)
        // With the bars hidden the persistent failure's pill shows the bars and the card's Switch
        // translator (it never retries a failure that cannot succeed).
        hideBars(app)
        let pillButton = app.buttons["translation_show_bars"].firstMatch
        XCTAssertTrue(pillButton.isThere(within: 5), "the persistent failure's pill shows the bars")
        pillButton.tap()
        XCTAssertTrue(back(app).isThere(within: 3), "the pill's tap shows the bars")
        XCTAssertTrue(app.buttons["translation_switch"].firstMatch.isThere(within: 3), "… and the card's Switch translator")
        XCTAssertTrue(app.staticTexts[invalid].isThere(within: 5), "the persistent failure's card: \(invalid)")
        // The failure (card or pill) never shows the key. While a sheet is open the banners are not in
        // the tree, so this is the place the search can reach them.
        assertNothingShows(app, "bad", "the persistent failure")
        screenshot(app, "translator-invalid-key")
        app.buttons["translation_switch"].firstMatch.tap()
        XCTAssertTrue(translatorRow(app, "deepl").isThere(within: 5), "Switch translator opens the picker")
        XCTAssertTrue(translatorRow(app, "deepl").isSelected, "DeepL is current")
        app.buttons["translator_edit_deepl"].tap()
        XCTAssertTrue(field.isThere(within: 5), "the pencil opens the key sheet")
        XCTAssertEqual(field.value as? String, "•••••••••• (existing key hidden)", "the stored key is never shown")
        let goodKey = "good-key:fx"
        enterKeyAndSave(app, goodKey)
        assertSheetsGone(app, "after the second Save")
        XCTAssertTrue(waitUntil(timeout: 30) { topTranslation.label == "[DEEPL] \(original)" },
                      "DeepL's text on top: \(topTranslation.label.prefix(80))")
        openTranslatorPicker(app)
        XCTAssertTrue(translatorRow(app, "deepl").label.contains("KEY CONFIGURED"), translatorRow(app, "deepl").label)
        XCTAssertTrue(element(app, "translator_usage_deepl").exists, "DeepL's usage line")
        // d. Reopened, the picker never shows the stored key's text.
        assertNothingShows(app, "good-key", "the reopened picker")
        screenshot(app, "translator-key-configured")

        // 4. Clear DeepL's key (at once, no confirmation): the key sheet goes, the picker stays; no
        // choice is left, so the reader is back on Offline HQ's own text, with no fallback strip.
        app.buttons["translator_edit_deepl"].tap()
        _ = field.isThere(within: 5)
        app.buttons["api_key_clear"].tap()
        XCTAssertTrue(waitForAbsence(field, timeout: 5), "Clear closes the key sheet")
        XCTAssertTrue(waitUntil(timeout: 10) { self.translatorRow(app, "deepl").label.contains("TAP TO ADD API KEY") },
                      "the key is gone: \(translatorRow(app, "deepl").label)")
        XCTAssertTrue(waitUntil(timeout: 10) { self.translatorRow(app, "bergamot").isSelected }, "Offline HQ serves again")
        dismissTranslatorPicker(app)
        XCTAssertTrue(waitUntil(timeout: 60) { topTranslation.label == offlineText },
                      "Offline HQ's own text again: \(topTranslation.label.prefix(80))")
        showBars(app)
        XCTAssertFalse(element(app, "translation_fallback_strip").exists, "no fallback strip")

        // 5. System: its languages are not downloaded — the card; Download (the double installs them)
        // → System's text, with no second tap.
        openTranslatorPicker(app)
        translatorRow(app, "system").tap()
        _ = waitForAbsence(translatorRow(app, "system"), timeout: 5)
        _ = waitForFailure(app)
        showBars(app)
        let needs = "System translation needs the English and German languages — tap Download"
        XCTAssertTrue(app.staticTexts[needs].isThere(within: 5), "the needs-download card: \(needs)")
        screenshot(app, "translator-system-download")
        app.buttons["translation_system_download"].tap()
        XCTAssertTrue(waitUntil(timeout: 30) { topTranslation.label == "[SYSTEM] \(original)" },
                      "System's text on top: \(topTranslation.label.prefix(80))")
        XCTAssertFalse(element(app, "translation_error_banner").exists || element(app, "translation_error_pill").exists,
                       "the banner is gone")

        // 6. Settings: the translator row names System, the en→de pack is listed, the cache holds
        // translations.
        showBars(app)
        back(app).tap()
        openSettings(app)
        let translatorSetting = element(app, "settings_translator_row")
        scrollSettings(app, to: translatorSetting)
        XCTAssertTrue(translatorSetting.staticTexts["System (Apple)"].exists, "the translator row names System")
        let pack = element(app, "settings_pack_en_de")
        scrollSettings(app, to: pack)
        XCTAssertTrue(pack.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'EN → DE · '")).count == 1,
                      "the en→de pack row")
        let cacheCount = element(app, "settings_cache_count")
        scrollSettings(app, to: cacheCount)
        XCTAssertGreaterThan(cachedCount(cacheCount), 0, "translations are cached")
        screenshot(app, "settings-translation")

        // Reader → Settings again: the screen still follows its streams (Clear → 0 comes from the
        // cache's count stream).
        app.buttons["Library"].firstMatch.tap()
        open(app, novel)
        showBars(app)
        back(app).tap()
        openSettings(app)
        scrollSettings(app, to: cacheCount)
        app.buttons["settings_cache_clear"].tap()
        let confirm = app.alerts.buttons["Clear"]
        XCTAssertTrue(confirm.isThere(within: 5), "Clear asks first")
        confirm.tap()
        XCTAssertTrue(waitUntil(timeout: 10) { self.cachedCount(cacheCount) == 0 }, "the cache is empty: \(cacheCount.label)")

        // Delete the pack. Back in the reader with Offline HQ picked: "Preparing translation…" (the
        // pack comes back from the packs folder), then the translation returns.
        scrollSettings(app, to: pack)
        app.buttons["settings_pack_delete_en_de"].tap()
        XCTAssertTrue(waitForAbsence(pack, timeout: 10), "the pack row goes")
        XCTAssertTrue(element(app, "settings_packs_empty").exists, "no pack")
        app.buttons["Library"].firstMatch.tap()
        open(app, novel)
        let reopened = settledPosition(app)
        XCTAssertTrue(reopened.samePlace(top), "the book reopens at its place: \(reopened), before \(top)")
        openTranslatorPicker(app)
        // The pack is fetched again; `-debugPackDelay` holds its model file back for
        // `packDelaySeconds`, so "Preparing translation…" lasts long enough for ordinary waits.
        translatorRow(app, "bergamot").tap()
        XCTAssertTrue(waitForAbsence(translatorRow(app, "bergamot"), timeout: 5), "the tap on Offline HQ landed: the picker closed")
        let pill = element(app, "translation_banner")
        XCTAssertTrue(waitUntil(timeout: 10) { pill.exists && pill.label.hasPrefix("Preparing translation") },
                      "the deleted pack is prepared again: \(pill.exists ? pill.label : "no pill")")
        XCTAssertTrue(waitUntil(timeout: 240) { topTranslation.label == offlineText },
                      "Offline HQ's text returns: \(topTranslation.label.prefix(80))")
        showBars(app)
        back(app).tap()
        openSettings(app)
        scrollSettings(app, to: cacheCount)
        XCTAssertTrue(waitUntil(timeout: 10) { self.cachedCount(cacheCount) > 0 },
                      "after two more tab switches the count still follows: \(cacheCount.label)")
        scrollSettings(app, to: pack)
        XCTAssertTrue(pack.exists, "… and the packs: en→de is back")

        // The keys live in the app's memory only: a key saved in Settings is gone after a relaunch
        // that keeps the data (a key in the Keychain would still be there).
        let change = app.buttons["settings_translator_change"]
        scrollSettings(app, to: change)
        change.tap()
        translatorRow(app, "google_cloud").tap()
        _ = field.isThere(within: 5)
        enterKeyAndSave(app, "kept-in-memory")
        assertSheetsGone(app, "after Save in Settings")
        sendToBackgroundAndTerminate(app)
        app = launch(["-debugTranslators"], packs: packs)
        waitForCards(app, [novel])
        openSettings(app)
        scrollSettings(app, to: change)
        _ = waitUntil(timeout: 10) { change.isEnabled }  // the settings are read
        change.tap()
        let google = translatorRow(app, "google_cloud")
        XCTAssertTrue(google.isThere(within: 5) && google.isSelected, "the choice outlived the relaunch")
        XCTAssertTrue(google.label.contains("TAP TO ADD API KEY"), "the key did not: \(google.label)")
    }

    /// The word popup (Plan 2D) on `en-novel.epub`, translated en→de by the real Offline HQ pack
    /// (`TEST_RUNNER_BERGAMOT_PACKS`, as `testTranslation`; skipped without it), with
    /// `-debugTranslators` for Quick Translate's canned "[QUICK_TRANSLATE] <text>". A long press of
    /// 0.8 s on the first line of a paragraph of the original (clearly over the list's 0.5 s) selects a
    /// word; the bubble is `reader_word_popup` (`word_popup_header`, `_text`, `_body`, `_close`), the
    /// selection's ends `selection_handle_start` / `_end`. Every press waits for that paragraph's own
    /// translation: a press while the pack installs can show the pack-missing text instead.
    func testWordPopup() throws {
        guard let packs = ProcessInfo.processInfo.environment["BERGAMOT_PACKS"], !packs.isEmpty else {
            throw XCTSkip("testWordPopup needs the en→de pack: TEST_RUNNER_BERGAMOT_PACKS=<repo>/ios/tools/bergamot/packs")
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: "\(packs)/ende/model.bin"), "no en→de pack in \(packs)")
        XCUIDevice.shared.orientation = .portrait
        addTeardownBlock { @MainActor in XCUIDevice.shared.orientation = .portrait }
        let app = launch(
            ["-debugFreshData", "-debugImport", books("en-novel.epub"), "-debugTarget", "de", "-debugTranslators"],
            packs: packs)
        waitForCards(app, [novel])
        open(app, novel)
        _ = waitUntil(timeout: 240) { self.awaitedOnScreen(app).isEmpty && !self.rowsOnScreen(app, "translation_").isEmpty }
        _ = waitForAbsence(back(app), timeout: 6)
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
        print("ReaderSmokeUITests.wordPopup: \(target.id) \"\(word)\" → \"\(wordTranslation)\"")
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
        print("ReaderSmokeUITests.wordPopup: \"\(sentence)\" → \"\(sentenceTranslation)\"")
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

    /// Saved words (Plan 4B) on `en-novel.epub`, translated en→de by the real Offline HQ pack
    /// (`TEST_RUNNER_BERGAMOT_PACKS`, as `testWordPopup`; skipped without it): the tab bar, Save in
    /// the word bubble (`word_popup_save`) with its notices (`transient_notice`), then the Words tab —
    /// the list, the search, the detail, the note and the delete. Existence, labels and values only:
    /// no frames, no sizes, nothing that depends on one column or two. On the iPhone the search field
    /// belongs to the list column, so the search runs before the detail is opened.
    func testSavedWords() throws {
        guard let packs = ProcessInfo.processInfo.environment["BERGAMOT_PACKS"], !packs.isEmpty else {
            throw XCTSkip("testSavedWords needs the en→de pack: TEST_RUNNER_BERGAMOT_PACKS=<repo>/ios/tools/bergamot/packs")
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: "\(packs)/ende/model.bin"), "no en→de pack in \(packs)")
        XCUIDevice.shared.orientation = .portrait
        addTeardownBlock { @MainActor in XCUIDevice.shared.orientation = .portrait }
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
        open(app, novel)
        _ = waitUntil(timeout: 240) { self.awaitedOnScreen(app).isEmpty && !self.rowsOnScreen(app, "translation_").isEmpty }
        _ = waitForAbsence(back(app), timeout: 6)
        let popup = element(app, "reader_word_popup")
        let save = element(app, "word_popup_save")
        let target = wordTarget(app)
        let w = pressWord(app, target)
        let t = bubbleTranslation(app)
        let word = w.lowercased()
        print("ReaderSmokeUITests.savedWords: \(target.id) \"\(w)\" → \"\(t)\"")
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

    /// Read aloud (Plan 4C) on `en-novel.epub`, translated en→de by the real Offline HQ pack
    /// (`TEST_RUNNER_BERGAMOT_PACKS`, as `testSavedWords`; skipped without it), under `-debugSpeech`:
    /// the real synthesizer over a silent output, whose last utterance is the Debug-only `debug_speech`
    /// element's value ("<voice>|<rate>|<pitch>|<text>|speaking" or "…|stopped"). German has no voice
    /// (`-debugSpeechNoVoice de`). Settings' section order and sliders, Test voice's no-voice notice,
    /// Listen in the bubble, the stops on leaving the reader and going to the background, Pronounce in
    /// Words. Existence, labels and values only: no frames, no sizes.
    func testReadAloud() throws {
        guard let packs = ProcessInfo.processInfo.environment["BERGAMOT_PACKS"], !packs.isEmpty else {
            throw XCTSkip("testReadAloud needs the en→de pack: TEST_RUNNER_BERGAMOT_PACKS=<repo>/ios/tools/bergamot/packs")
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: "\(packs)/ende/model.bin"), "no en→de pack in \(packs)")
        XCUIDevice.shared.orientation = .portrait
        addTeardownBlock { @MainActor in XCUIDevice.shared.orientation = .portrait }
        let app = launch(
            ["-debugFreshData", "-debugImport", books("en-novel.epub"), "-debugTarget", "de", "-debugTranslators",
             "-debugSpeech", "-debugSpeechNoVoice", "de"],
            packs: packs)
        waitForCards(app, [novel])
        let probe = element(app, "debug_speech")
        XCTAssertTrue(probe.isThere(within: 10), "-debugSpeech's probe")
        XCTAssertEqual(speechNow(app), "", "nothing spoken yet")

        // 1. Settings: the section after Storage and before About, the two values, the rate moved,
        // Test voice in the target's language (German: no voice).
        openSettings(app)
        let testVoice = element(app, "settings_test_voice")
        scrollSettings(app, to: testVoice)
        XCTAssertTrue(testVoice.exists, "Test voice")
        // The row's texts are hidden from accessibility: each slider carries its label and value.
        let rateSlider = app.sliders["settings_tts_rate"]
        let rateValue = { rateSlider.value as? String ?? "-" }
        XCTAssertEqual(rateSlider.label, "Speech rate")
        XCTAssertEqual(rateValue(), "×1.00", "the default rate")
        XCTAssertEqual(app.sliders["settings_tts_pitch"].value as? String, "×1.00", "the default pitch")
        // The tree holds the rows on screen only: Read aloud and About after short drags down (until
        // About is in the tree), then Storage and Read aloud after short drags back up.
        let form = app.collectionViews.firstMatch
        for _ in 0..<6 where !settingsHeaders(app).contains("about") {
            form.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55))
                .press(forDuration: 0.2, thenDragTo: form.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)))
        }
        XCTAssertEqual(settingsHeaders(app).filter { $0 != "storage" }, ["read aloud", "about"], "Read aloud above About")
        for _ in 0..<6 where !settingsHeaders(app).starts(with: ["storage", "read aloud"]) {
            form.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
                .press(forDuration: 0.2, thenDragTo: form.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55)))
        }
        XCTAssertEqual(Array(settingsHeaders(app).prefix(2)), ["storage", "read aloud"], "Read aloud below Storage")
        scrollSettings(app, to: testVoice)
        // A real drag to the end moves the slider and its value well up. The synthesized drag may stop
        // just short of the end (×1.86 seen on the iPad), so ×1.50 is enough.
        // That Listen speaks at the rate set here is `AppContainerTests`' "the speech rate set in
        // Settings is the rate the open reader's Listen speaks with".
        rateSlider.adjust(toNormalizedSliderPosition: 1.0)
        XCTAssertTrue(waitUntil(timeout: 3) { (Double(rateValue().dropFirst()) ?? 0) >= 1.5 },
                      "a drag to the end moves the rate slider to ×1.50 or more: \(rateValue())")
        print("ReaderSmokeUITests.readAloud: rate \(rateValue())")
        testVoice.tap()
        XCTAssertTrue(
            noticeReads(app, "No German voice on this device — add one in Settings › Accessibility › Spoken Content"),
            "Test voice speaks the target, German: no voice")
        XCTAssertEqual(speechNow(app), "", "… and nothing is spoken")

        // 2. Listen: the selected original, in English, not at the default rate ("0.50", the utterance's
        // rate at ×1.00): the slider's change reached the app's own synthesizer. The bubble stays.
        app.buttons["Library"].firstMatch.tap()
        openTranslated(app)
        let popup = element(app, "reader_word_popup")
        let listen = element(app, "word_popup_listen")
        let w = pressWord(app, wordTarget(app))
        print("ReaderSmokeUITests.readAloud: \"\(w)\"")
        XCTAssertTrue(listen.exists, "the bubble has Listen")
        listen.tap()
        XCTAssertTrue(waitUntil(timeout: 3) {
            let now = self.speechNow(app)
            return now.hasPrefix("debug.en|") && now.hasSuffix("|1.00|\(w)|speaking")
        }, "Listen speaks \"\(w)\" in English: \(speechNow(app))")
        XCTAssertFalse(speechNow(app).hasPrefix("debug.en|0.50|"),
                       "Listen does not speak at the default rate: \(speechNow(app))")
        XCTAssertTrue(popup.exists, "the bubble stays after Listen")

        // 3. The stops: leaving the reader, then the app going to the background.
        closeBubble(app)
        showBars(app)
        back(app).tap()
        XCTAssertTrue(speechEnds(app, "|stopped"), "leaving the reader stops the speech: \(speechNow(app))")
        openTranslated(app)
        pressWord(app, wordTarget(app))
        listen.tap()
        XCTAssertTrue(speechEnds(app, "|speaking"), "precondition: Listen again: \(speechNow(app))")
        // The reference frame is the settled bubble's: its height follows its body ("Translating…"
        // is one mono line, the translation a serif line and maybe a notice) and it sits on the bottom.
        _ = bubbleTranslation(app)
        let bubbleFrame = popup.frame
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) || app.state == .runningBackgroundSuspended,
                      "precondition: the app went to the background")
        app.activate()
        XCTAssertTrue(speechEnds(app, "|stopped"), "going to the background stops the speech: \(speechNow(app))")
        // `activate()` returns while the system still zooms the app in: on the iPad the bubble was
        // seen at 80–93 % of its size, off its place. That a tap then misses Close is the likely
        // cause of a red "the bubble closes" here (seen twice in full runs, not reproduced). The
        // precondition also pins that returning from the background does not move the bubble.
        XCTAssertTrue(waitUntil(timeout: 5) { popup.frame == bubbleFrame },
                      "precondition: back from the background, the bubble is where it was: \(popup.frame), not \(bubbleFrame)")

        // 4. Pronounce: the saved word, in its own language (English), never the target's.
        closeBubble(app)
        let target = wordTarget(app)
        let saved = pressWord(app, target)
        _ = bubbleTranslation(app)
        element(app, "word_popup_save").tap()
        XCTAssertTrue(noticeReads(app, "Saved to dictionary"), "the word saved")
        let word = saved.lowercased()
        closeBubble(app)
        showBars(app)
        back(app).tap()
        openWordsTab(app)
        let row = element(app, "word_row_en_\(word)")
        XCTAssertTrue(row.isThere(within: 10), "the saved word's row")
        row.tap()
        let pronounce = element(app, "word_detail_pronounce")
        XCTAssertTrue(pronounce.isThere(within: 5), "the detail has Pronounce")
        pronounce.tap()
        XCTAssertTrue(waitUntil(timeout: 3) {
            let now = self.speechNow(app)
            return now.hasPrefix("debug.en|") && now.hasSuffix("|1.00|\(word)|speaking")
        }, "Pronounce speaks \"\(word)\" in English: \(speechNow(app))")
    }

    /// The `debug_speech` probe's value now ("" before the first utterance).
    private func speechNow(_ app: XCUIApplication) -> String {
        snapshotElements(app) { $0 == "debug_speech" }["debug_speech"]?.value ?? "-"
    }

    /// Whether the probe's value ends with `suffix` within 3 s.
    private func speechEnds(_ app: XCUIApplication, _ suffix: String) -> Bool {
        waitUntil(timeout: 3) { self.speechNow(app).hasSuffix(suffix) }
    }

    /// Opens the novel and waits for the translations on screen (as `testSavedWords`).
    private func openTranslated(_ app: XCUIApplication) {
        open(app, novel)
        _ = waitUntil(timeout: 240) { self.awaitedOnScreen(app).isEmpty && !self.rowsOnScreen(app, "translation_").isEmpty }
        _ = waitForAbsence(back(app), timeout: 6)
    }

    /// Closes the word bubble when one shows.
    private func closeBubble(_ app: XCUIApplication) {
        let popup = element(app, "reader_word_popup")
        guard popup.exists else { return }
        element(app, "word_popup_close").tap()
        XCTAssertTrue(waitForAbsence(popup, timeout: 3), "the bubble closes")
    }

    /// Settings' section headers Storage, Read aloud and About in the accessibility tree's order
    /// (lower-cased: the header's case is the system's), each once.
    private func settingsHeaders(_ app: XCUIApplication) -> [String] {
        guard let root = try? app.snapshot() else { return [] }
        let wanted: Set = ["storage", "read aloud", "about"]
        var found: [String] = []
        func visit(_ node: any XCUIElementSnapshot) {
            let label = node.label.lowercased()
            if node.elementType == .staticText, wanted.contains(label), !found.contains(label) { found.append(label) }
            for child in node.children { visit(child) }
        }
        visit(root)
        return found
    }

    /// The tab bar's buttons, left to right (a bar at the bottom on the iPhone, at the top on the iPad).
    private func tabNames(_ app: XCUIApplication) -> [String] {
        let names: Set = ["Library", "Catalog", "Almanac", "Words", "Settings"]
        let bar = app.tabBars.firstMatch
        let buttons = (bar.exists ? bar.buttons : app.buttons).allElementsBoundByIndex
            .filter { names.contains($0.label) }
            .map { (label: $0.label, frame: $0.frame) }
        // The tabs share a line: a button of the same name elsewhere (a toolbar's Settings) does not.
        guard let library = buttons.first(where: { $0.label == "Library" }) else { return [] }
        let ordered = buttons.filter { abs($0.frame.midY - library.frame.midY) < 8 }
            .sorted { $0.frame.minX < $1.frame.minX }
            .map(\.label)
        // On the iPad each tab is reported twice, side by side in the order: one name each.
        return ordered.enumerated().filter { $0.offset == 0 || ordered[$0.offset - 1] != $0.element }.map(\.element)
    }

    private func openWordsTab(_ app: XCUIApplication) {
        let tab = app.buttons["Words"].firstMatch
        XCTAssertTrue(tab.isThere(within: 10), "the Words tab")
        tab.tap()
        XCTAssertTrue(element(app, "words_count").isThere(within: 10), "the Words tab opens")
    }

    /// Whether the transient notice reads `text` within 3 s (it shows for 2 s).
    /// Read from one snapshot: the notice can go between an `exists` and a `label` query.
    private func noticeReads(_ app: XCUIApplication, _ text: String) -> Bool {
        var shown = "-"
        let read = waitUntil(timeout: 3, every: 0.1) {
            shown = self.snapshotElements(app) { $0 == "transient_notice" }["transient_notice"]?.label ?? "-"
            return shown == text
        }
        if !read { print("ReaderSmokeUITests.savedWords: the notice read \"\(shown)\", not \"\(text)\"") }
        return read
    }

    /// Whether a session begun at `started` less the 300 s head start began on today's local date (the
    /// app counts "today" from local midnight in the device's calendar, as here).
    static func sessionsStartedToday(since started: Date, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        calendar.isDate(started.addingTimeInterval(-300), inSameDayAs: now)
    }

    /// Reading sessions and the Almanac (Plan 4D) on `en-novel.epub`, no pack. `-debugSessionHeadStart
    /// 300` makes every session 300 s plus the real time it lasted, so k sessions show N minutes with
    /// 5k ≤ N ≤ 5k + ⌊E / 60⌋, E the test's own time from the first open to the last leave: a lost
    /// session falls below 5k and a doubled one above the bound while E < 300 s. "Today" is since local
    /// midnight, so "+N MIN TODAY" is checked strictly only when the first (backdated) session began
    /// today; across midnight it may be absent or smaller (`sessionsStartedToday`). Nothing else depends
    /// on the date (no streak, no day count, no week bars). Existence, labels and values only: no
    /// frames, no sizes.
    func testAlmanac() {
        XCUIDevice.shared.orientation = .portrait
        addTeardownBlock { @MainActor in XCUIDevice.shared.orientation = .portrait }
        var app = launch(["-debugFreshData", "-debugImport", books("en-novel.epub"), "-debugSessionHeadStart", "300"])
        waitForCards(app, [novel])

        // 1. The tabs, the empty Almanac in every range, the Library with nothing read (J-LIB-10, ALM-005).
        XCTAssertEqual(tabNames(app), ["Library", "Catalog", "Almanac", "Words", "Settings"], "the tabs in order")
        openAlmanacTab(app)
        let emptyTitle = element(app, "almanac_empty_title")
        let weekChart = element(app, "almanac_week_chart")
        XCTAssertTrue(emptyTitle.isThere(within: 10), "the empty Almanac")
        XCTAssertEqual(emptyTitle.label, "Open a book to start tracking your reading.")
        XCTAssertFalse(weekChart.exists, "no week chart while empty")
        for range in ["Month", "Year", "All time", "Week"] {
            rangeButton(app, range).tap()
            XCTAssertTrue(waitUntil(timeout: 3) { self.rangeButton(app, range).isSelected }, "precondition: \(range) selected")
            XCTAssertTrue(emptyTitle.exists, "still empty on \(range)")
            XCTAssertEqual(emptyTitle.label, "Open a book to start tracking your reading.", "on \(range)")
            XCTAssertFalse(weekChart.exists, "no week chart on \(range)")
        }
        app.buttons["Library"].firstMatch.tap()
        let streak = element(app, "library_streak")
        let statsLine = element(app, "library_stats_line")
        XCTAssertTrue(streak.isThere(within: 10), "the streak ribbon")
        XCTAssertFalse(statsLine.exists, "no summary line before any reading")
        XCTAssertEqual(streak.label, "Start your streak")
        XCTAssertEqual(streak.value as? String, "0/180m")

        // 2. Two sessions: one ended by going to the background, one by Back.
        let started = Date()
        open(app, novel)
        dragText(app, by: -200, hold: true) // the book is started: the Continue card shows later
        let probeFrame = probe(app).frame
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) || app.state == .runningBackgroundSuspended,
                      "precondition: the app went to the background")
        app.activate()
        // The reader never left the tree, and `activate()` returns while the system still zooms the app
        // in: it is back once the probe is where it was (a tap during the zoom may miss).
        XCTAssertTrue(waitUntil(timeout: 10) { self.probe(app).exists && self.probe(app).frame == probeFrame },
                      "precondition: the reader is back")
        showBars(app)
        back(app).tap()
        var elapsed = Date().timeIntervalSince(started)
        print("ReaderSmokeUITests.almanac: two sessions in \(Int(elapsed)) s")
        XCTAssertLessThan(elapsed, 240, "too slow to tell a lost or doubled session")

        // 3. The Library (k = 2): the line, the ribbon's ratio and "+N MIN TODAY", one N.
        // The line shows the first session's minutes until the second's write lands: wait for the bound.
        var n = -1
        XCTAssertTrue(waitUntil(timeout: 10) {
            n = self.statsMinutes(statsLine)
            return self.minutesInBound(n, sessions: 2, elapsed: elapsed)
        }, "\(n) minutes for 2 sessions in \(Int(elapsed)) s: \(statsLine.exists ? statsLine.label : "no line")")
        XCTAssertEqual(statsLine.label, "\(n) minutes of reading this week · 0 words saved.")
        XCTAssertEqual(streak.value as? String, "\(n)/180m")
        // "Today" is since local midnight: the sessions started (backdated by the head start) on an
        // earlier day count in the week but not today. Strict when the first one began today.
        let today = element(app, "continue_minutes_today")
        if Self.sessionsStartedToday(since: started) {
            XCTAssertTrue(today.isThere(within: 5), "+N MIN TODAY on the Continue card")
            XCTAssertEqual(today.label, "+\(n) MIN TODAY")
        } else {
            _ = today.isThere(within: 5)
            if today.exists {
                let m = Int(today.label.dropFirst().prefix { $0.isNumber }) ?? -1
                XCTAssertTrue((0...n).contains(m), "across midnight at most \(n) today: \(today.label)")
            }
            print("ReaderSmokeUITests.almanac: the sessions began before midnight; today: \(today.exists ? today.label : "none")")
        }
        screenshot(app, "library-summary")

        // 4. The Almanac (k = 2).
        openAlmanacTab(app)
        let minutes = element(app, "almanac_stat_minutes")
        XCTAssertTrue(minutes.isThere(within: 10), "the minutes block")
        XCTAssertEqual(minutes.label, "\(n) minutes")
        XCTAssertEqual(minutes.value as? String, "of 180 this week")
        XCTAssertEqual(element(app, "almanac_stat_pages").label, "\(2 * n) pages")
        let heatmap = element(app, "almanac_heatmap")
        scrollAlmanac(app, until: heatmap)
        XCTAssertTrue((heatmap.value as? String ?? "").hasSuffix(" · \(n) MIN"), "the heatmap: \(heatmap.value ?? "-")")
        let book = element(app, "almanac_book_0")
        scrollAlmanac(app, until: book)
        XCTAssertEqual(book.label, novel)
        XCTAssertEqual(book.value as? String, "\(n)M")
        let language = element(app, "almanac_lang_0")
        scrollAlmanac(app, until: language)
        XCTAssertEqual(language.label, "EN")
        XCTAssertEqual(language.value as? String, "\(n) MIN")
        screenshot(app, "almanac")
        rangeButton(app, "All time").tap()
        XCTAssertTrue(waitUntil(timeout: 3) { (minutes.value as? String) == "all time" },
                      "All time: \(minutes.value ?? "-")")

        // 5. A third session ended by going away, then the process killed the moment XCUITest reports
        // the app in the background (Review Focus 1). The tracker ends the session on UIKit's
        // did-enter-background and writes it at once: measured about 0.63 s after Home, before the
        // background is reported (about 1.0 s). Before that fix the write's task waited about 256 ms for
        // the main actor after SwiftUI's `.background` phase, and this kill lost the session.
        app.buttons["Library"].firstMatch.tap()
        open(app, novel)
        XCUIDevice.shared.press(.home)
        elapsed = Date().timeIntervalSince(started)
        sendToBackgroundAndTerminate(app, homePressed: true)
        XCTAssertLessThan(elapsed, 240, "too slow to tell a lost or doubled session")
        app = launch([])
        openAlmanacTab(app)
        // The minutes block's label after the relaunch (absent: the bound fails with m = -1).
        let relaunched = element(app, "almanac_stat_minutes")
        var m = -1
        XCTAssertTrue(waitUntil(timeout: 10) {
            m = relaunched.exists ? Int(relaunched.label.split(separator: " ").first ?? "") ?? -1 : -1
            return self.minutesInBound(m, sessions: 3, elapsed: elapsed)
        }, "\(m) minutes (-1: no minutes block) for 3 sessions in \(Int(elapsed)) s after the relaunch")
    }

    private func openAlmanacTab(_ app: XCUIApplication) {
        let tab = app.buttons["Almanac"].firstMatch
        XCTAssertTrue(tab.isThere(within: 10), "the Almanac tab")
        tab.tap()
        XCTAssertTrue(element(app, "almanac_range").isThere(within: 10), "the Almanac tab opens")
    }

    /// The range picker's segment `label`.
    private func rangeButton(_ app: XCUIApplication, _ label: String) -> XCUIElement {
        element(app, "almanac_range").buttons[label].firstMatch
    }

    /// Short drags up on the Almanac until `target` is in the tree (at most six).
    private func scrollAlmanac(_ app: XCUIApplication, until target: XCUIElement) {
        let window = app.windows.firstMatch
        for _ in 0..<6 where !target.exists {
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
                .press(forDuration: 0.2, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)))
        }
        XCTAssertTrue(target.exists, "precondition: \(target) in the tree")
    }

    /// N of "N minutes of reading this week · 0 words saved.", or -1.
    private func statsMinutes(_ line: XCUIElement) -> Int {
        guard line.exists, let match = line.label.firstMatch(of: /^(\d+) minutes? of reading this week/) else { return -1 }
        return Int(match.1) ?? -1
    }

    /// 5k ≤ n ≤ 5k + ⌊elapsed / 60⌋: each of k sessions has `-debugSessionHeadStart 300`'s 5 minutes.
    private func minutesInBound(_ n: Int, sessions k: Int, elapsed: TimeInterval) -> Bool {
        n >= 5 * k && n <= 5 * k + Int(elapsed / 60)
    }

    /// Bookmarks (Plan 4A): the top bar's button and its sheet — add, the list, a jump, remove, a
    /// relaunch, a bookmark on a book's last screen. No packs: translation plays no part here.
    func testBookmarks() {
        XCUIDevice.shared.orientation = .portrait
        addTeardownBlock { @MainActor in XCUIDevice.shared.orientation = .portrait }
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

    // MARK: - Bookmarks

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

    /// Waits until `element`'s label is `label` (looks first, as `isThere`).
    private func waitForLabel(_ element: XCUIElement, _ label: String, timeout: TimeInterval = 5) -> Bool {
        if element.exists, element.label == label { return true }
        let matches = expectation(for: NSPredicate(format: "label == %@", label), evaluatedWith: element)
        return XCTWaiter().wait(for: [matches], timeout: timeout) == .completed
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

    // MARK: - Word popup

    /// A paragraph of the original whose first line is in the upper middle of the screen (below the
    /// top bar, above any bubble), long enough to have several words on it, with its translation in.
    private func wordTarget(_ app: XCUIApplication) -> (id: String, text: String, frame: CGRect) {
        let height = app.windows.firstMatch.frame.height
        var found: (id: String, text: String, frame: CGRect)?
        // Tall two-column paragraphs may leave no first line there: a slow drag brings the next one.
        for attempt in 0..<6 {
            if attempt > 0 { dragText(app, by: -height * 0.15, hold: true) }
            _ = waitUntil(timeout: 10) {
                let rows = self.snapshotElements(app) { $0.hasPrefix("original_") || $0.hasPrefix("translation_") }
                let inPlace = rows.filter { id, row in
                    id.hasPrefix("original_") && row.label.utf16.count > 40
                        && row.frame.minY > height * 0.25 && row.frame.minY < height * 0.5
                }
                // Its translation in (with none in place, drag at once).
                let candidates = inPlace.filter { id, _ in
                    rows["translation_" + id.dropFirst("original_".count)].map { $0.label != self.awaited } ?? false
                }
                found = candidates.min { $0.value.frame.minY < $1.value.frame.minY }.map { ($0.key, $0.value.label, $0.value.frame) }
                return found != nil || inPlace.isEmpty
            }
            if let found { return found }
        }
        XCTFail("no translated paragraph with its first line in the upper middle of the screen")
        return ("", "", .zero)
    }

    /// A still press of 0.8 s on the first word-ish point of `target`'s first line.
    private func pressOn(_ app: XCUIApplication, _ target: (id: String, text: String, frame: CGRect)) {
        // The text view is 4 pt larger than its text on every side: 20 pt into the line, its middle.
        window(app).withOffset(CGVector(dx: target.frame.minX + 24, dy: target.frame.minY + 16)).press(forDuration: 0.8)
    }

    /// Long-presses `target` and returns the selected text once the bubble shows it.
    @discardableResult
    private func pressWord(_ app: XCUIApplication, _ target: (id: String, text: String, frame: CGRect)) -> String {
        pressOn(app, target)
        let popup = element(app, "reader_word_popup")
        XCTAssertTrue(popup.isThere(within: 3), "a long press on \(target.id) opens the bubble")
        return element(app, "word_popup_text").label
    }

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

    /// The bubble's body now ("" without one).
    private func bodyText(_ app: XCUIApplication) -> String {
        let body = element(app, "word_popup_body")
        return body.exists ? body.label : ""
    }

    /// The bubble's translation once it is neither awaited nor a progress.
    private func bubbleTranslation(_ app: XCUIApplication) -> String {
        var text = ""
        let arrived = waitUntil(timeout: 30) {
            text = self.bodyText(app)
            return !text.isEmpty && text != "Translating…" && text != "Release to translate"
                && !text.hasPrefix("Downloading language model")
        }
        XCTAssertTrue(arrived, "the bubble's translation arrives: \(text)")
        return text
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

    /// The window's top-left corner.
    private func window(_ app: XCUIApplication) -> XCUICoordinate {
        app.windows.firstMatch.coordinate(withNormalizedOffset: .zero)
    }

    // MARK: - Translators

    private func translatorRow(_ app: XCUIApplication, _ name: String) -> XCUIElement {
        app.buttons["translator_row_\(name)"]
    }

    /// The top bar's Translator opens the picker.
    private func openTranslatorPicker(_ app: XCUIApplication) {
        showBars(app)
        app.buttons["reader:translatorPickerButton"].tap()
        _ = translatorRow(app, "bergamot").isThere(within: 5)
    }

    /// Drags the picker down by its title until it closes.
    private func dismissTranslatorPicker(_ app: XCUIApplication) {
        let bottom = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 1))
        let title = app.staticTexts["Choose provider"]
        for _ in 0..<3 where title.exists {
            title.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.1, thenDragTo: bottom)
            _ = waitForAbsence(title, timeout: 2)
        }
        _ = waitForAbsence(translatorRow(app, "bergamot"), timeout: 5)
    }

    /// Types `key` into the key sheet's secure field and saves. Before Save, the typed key is neither
    /// the field's value nor its label, nor any element's (b).
    private func enterKeyAndSave(_ app: XCUIApplication, _ key: String) {
        let field = element(app, "api_key_field")
        field.tap()
        field.typeText(key)
        let value = field.value as? String ?? ""
        XCTAssertFalse(value.contains(key), "the field's value is not the key: \(value)")
        XCTAssertFalse(field.label.contains(key), "the field's label is not the key: \(field.label)")
        assertNothingShows(app, key, "the key sheet")
        app.buttons["api_key_save"].tap()
    }

    /// No element's label or value holds `text`, the book's paragraphs aside.
    private func assertNothingShows(_ app: XCUIApplication, _ text: String, _ what: String) {
        guard let root = try? app.snapshot() else { return XCTFail("\(what): no snapshot") }
        var shown: [String] = []
        func visit(_ node: any XCUIElementSnapshot) {
            // The book's own text (behind the sheets) may hold a short key such as `bad`.
            // Only the paragraph cells (`original_<c>_<p>`, `translation_<c>_<p>`): the banners
            // (`translation_error_banner`, …) are searched.
            if node.identifier.wholeMatch(of: /(original|translation)_\d+_\d+/) != nil { return }
            let value = node.value as? String ?? ""
            if node.label.contains(text) || value.contains(text) { shown.append(node.identifier) }
            for child in node.children { visit(child) }
        }
        visit(root)
        XCTAssertEqual(shown, [], "\(what): elements showing the key")
    }

    /// a. After Save both sheets are gone: neither the key field nor any picker row.
    private func assertSheetsGone(_ app: XCUIApplication, _ what: String) {
        XCTAssertTrue(waitForAbsence(element(app, "api_key_field"), timeout: 5), "\(what): the key sheet is gone")
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'translator_row_'"))
        XCTAssertTrue(waitUntil(timeout: 5) { rows.count == 0 }, "\(what): the picker is gone")
    }

    /// Waits for a failure or needs-download banner, in either form (the card with the bars, the
    /// pill without them).
    private func waitForFailure(_ app: XCUIApplication) -> Bool {
        waitUntil(timeout: 30) {
            self.element(app, "translation_error_banner").exists || self.element(app, "translation_error_pill").exists
        }
    }

    private func openSettings(_ app: XCUIApplication) {
        app.buttons["Settings"].firstMatch.tap()
        _ = app.navigationBars["Settings"].isThere(within: 5)
    }

    /// Scrolls Settings until `target` is on screen: down first, then back up.
    private func scrollSettings(_ app: XCUIApplication, to target: XCUIElement) {
        let form = app.collectionViews.firstMatch
        let screen = app.windows.firstMatch.frame
        func visible() -> Bool {
            target.exists && target.isHittable && target.frame.maxY < screen.maxY - 100 && target.frame.minY > screen.minY + 80
        }
        for _ in 0..<10 where !visible() { form.swipeUp(velocity: .slow) }
        for _ in 0..<14 where !visible() { form.swipeDown(velocity: .slow) }
    }

    /// The number in "Cached translations: N"; -1 if the label is not that.
    private func cachedCount(_ label: XCUIElement) -> Int {
        guard label.exists, let match = label.label.firstMatch(of: /Cached translations: (\d+)/) else { return -1 }
        return Int(match.1) ?? -1
    }

    // MARK: - Translation

    /// The rows on screen whose identifier starts with `prefix`, read in one snapshot: id → frame
    /// and label.
    private func rowsOnScreen(_ app: XCUIApplication, _ prefix: String) -> [String: (frame: CGRect, label: String)] {
        guard let root = try? app.snapshot() else { return [:] }
        let window = app.windows.firstMatch.frame
        var rows: [String: (frame: CGRect, label: String)] = [:]
        func visit(_ node: any XCUIElementSnapshot) {
            if node.identifier.hasPrefix(prefix), node.frame.height > 0, node.frame.intersects(window) {
                rows[node.identifier] = (node.frame, node.label)
            }
            for child in node.children { visit(child) }
        }
        visit(root)
        return rows
    }

    /// The elements whose identifier passes `wanted`, read in one snapshot: id → frame, label, value.
    private func snapshotElements(
        _ app: XCUIApplication, _ wanted: (String) -> Bool
    ) -> [String: (frame: CGRect, label: String, value: String)] {
        guard let root = try? app.snapshot() else { return [:] }
        var found: [String: (frame: CGRect, label: String, value: String)] = [:]
        func visit(_ node: any XCUIElementSnapshot) {
            if wanted(node.identifier) { found[node.identifier] = (node.frame, node.label, node.value as? String ?? "") }
            for child in node.children { visit(child) }
        }
        visit(root)
        return found
    }

    /// The translations on screen still awaited.
    private func awaitedOnScreen(_ app: XCUIApplication) -> [String] {
        rowsOnScreen(app, "translation_").filter { $0.value.label == awaited }.keys.sorted()
    }

    /// Polls `condition` every `every` seconds until it holds or `timeout` ends.
    private func waitUntil(timeout: TimeInterval, every: TimeInterval = 0.25, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if condition() { return true }
            Thread.sleep(forTimeInterval: every)
        } while Date() < deadline
        return condition()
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
            XCTFail("\(what): \(id), now on top, was not on screen before the drag")
            return (0, awaitedBefore, end)
        }
        let travel = from - to
        // Which side of the drag the translations came on: awaited before the finger, after it, at rest.
        print("ReaderSmokeUITests.translationDrag \(what): \(id) moved \(travel) pt, awaited \(awaitedBefore) before the finger, \(awaitedAtLift) after the lift, \(awaitedOnScreen(app).count) at rest")
        // A masthead on top names the paragraph below it (offset 0), which is then not at the top edge.
        let masthead = element(app, "masthead_\(top.chapter)")
        let mastheadOnTop = top.paragraph == 0 && masthead.exists && masthead.frame.maxY > topOfList(app) + 1
        if !mastheadOnTop { assertOnTop(app, top, what) }
        return (travel, awaitedBefore, end)
    }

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
        print("ReaderSmokeUITests.stillArrive \(what): \(start) → \(now), arrived \(arrived)")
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
                print("ReaderSmokeUITests.aim \(attempt): \(place) is \(row) pt, under \(minRow): scrolled past")
                place = settledPosition(app)
                continue
            }
            let wanted = depth(row)
            if abs(place.offset - wanted) <= 8 { return (place, row) }
            let move = CGFloat(wanted - place.offset)
            // A slow drag moves the text by the finger's travel less the 10 pt touch slop.
            dragText(app, by: move > 0 ? -(move + 10) : -(move - 10), hold: true)
            let now = settledPosition(app)
            print("ReaderSmokeUITests.aim \(attempt): \(place) → \(now), wanted offset \(wanted) in a \(row) pt row")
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
        print("ReaderSmokeUITests.rotation \(deep ? "deep" : "shallow"): before \(before) (row \(portraitRow)), landscape \(landscape) (row \(landscapeRow), clamped \(clamped))")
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
        print("ReaderSmokeUITests.rotation \(deep ? "deep" : "shallow"): portrait again \(portrait), \(String(format: "%.1f", elapsed)) s after the rotation")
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
        /// The same paragraph, scrolled into by no more than `other` (a row that became shorter than the
        /// part scrolled past keeps its last point at the top: the jump's clamp).
        func keptOrClamped(_ other: Place) -> Bool { sameParagraph(other) && offset <= other.offset + 1 }
        var description: String { "\(chapter):\(paragraph):\(offset)" }
    }

    /// en-novel's paragraphs before chapter `c`, plus `p`.
    private func paragraphOrdinal(_ place: Place) -> Int {
        Self.novelChapterSizes.prefix(place.chapter).reduce(0, +) + place.paragraph
    }

    private func probe(_ app: XCUIApplication) -> XCUIElement { element(app, "reader_position") }

    private func position(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) -> Place {
        let probe = probe(app)
        XCTAssertTrue(probe.isThere(within: 10), "reader_position", file: file, line: line)
        guard let value = probe.value as? String, let place = Place(value) else {
            XCTFail("reader_position reads \(String(describing: probe.value))", file: file, line: line)
            return Place(-1, -1, -1)
        }
        return place
    }

    /// The reported place once neither it nor its paragraph on screen has changed for a second. The
    /// paragraph's frame is watched too because the place is reported 300 ms after it last changed:
    /// while a fling still runs (after `withoutIdleWait`) or a new layout is under way the probe can
    /// read the old place for longer than the quiet second. A paragraph that is not in the tree (its
    /// row left the screen, the place not reported yet) is never settled: nothing shows it stands still.
    private func settledPosition(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) -> Place {
        var last = placeOnScreen(app, file: file, line: line)
        var since = Date()
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            Thread.sleep(forTimeInterval: 0.25)
            let now = placeOnScreen(app, file: file, line: line)
            if now != last || now.frame == nil {
                last = now
                since = Date()
            } else if Date().timeIntervalSince(since) >= 1 {
                return now.place
            }
        }
        XCTFail("the place did not settle: \(last.place)\(last.frame == nil ? ", its paragraph is not on screen" : "")",
                file: file, line: line)
        return last.place
    }

    /// The reported place and the frame of its paragraph (nil when it is not laid out), from one snapshot.
    private func placeOnScreen(_ app: XCUIApplication, file: StaticString, line: UInt) -> PlaceOnScreen {
        let elements = snapshotElements(app) { $0 == "reader_position" || $0.hasPrefix("original_") }
        // No probe in the snapshot: `position` waits for it, and fails without it.
        let place = elements["reader_position"].flatMap { Place($0.value) } ?? position(app, file: file, line: line)
        return PlaceOnScreen(place: place, frame: elements["original_\(place.chapter)_\(place.paragraph)"]?.frame)
    }

    private struct PlaceOnScreen: Equatable {
        let place: Place
        let frame: CGRect?
    }

    // MARK: - Gestures

    /// Turns the device and waits until the app's window has turned: everything read before that is
    /// the old orientation's. The window's frame flips at the turn's start: what is read next must wait
    /// for the turn's end itself (`settledPosition`, or `rotate(_:to:settling:)`).
    private func rotate(_ app: XCUIApplication, to orientation: UIDeviceOrientation) {
        XCUIDevice.shared.orientation = orientation
        XCTAssertTrue(waitUntil(timeout: 5, every: 0.1) {
            let frame = app.windows.firstMatch.frame
            return (frame.width > frame.height) == orientation.isLandscape
        }, "precondition: the window turned: \(app.windows.firstMatch.frame)")
    }

    /// `rotate`, then waits until `element` has another frame than before the turn and has kept it for a
    /// second: the turn is over, and what it might do to `element`'s screen a moment later has had its
    /// time. Fails when `element` is gone.
    private func rotate(
        _ app: XCUIApplication, to orientation: UIDeviceOrientation, settling element: XCUIElement,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let before = element.frame
        rotate(app, to: orientation)
        var last: CGRect?
        var since = Date()
        let settled = waitUntil(timeout: 10) {
            let now = element.exists ? (try? element.snapshot())?.frame : nil
            if now == nil || now == before || now != last {
                last = now
                since = Date()
                return false
            }
            return Date().timeIntervalSince(since) >= 1
        }
        XCTAssertTrue(settled, "after the turn \(element) is there and stands still: \(before) → \(last.map { "\($0)" } ?? "gone")",
                      file: file, line: line)
    }

    private func center(_ app: XCUIApplication) -> XCUICoordinate {
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
    }

    private func tapText(_ app: XCUIApplication) { center(app).tap() }

    /// A drag of the text by `dy` points (negative: forward). With `hold`, the finger rests before it
    /// lifts, so a long drag does not fling (a short one is kept from flinging by its speed, below).
    /// `x`: where across the window (0.5, the middle, is the divider's strip in two columns).
    private func dragText(_ app: XCUIApplication, by dy: CGFloat, hold: Bool, x: CGFloat = 0.5) {
        let start = app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.5))
            .withOffset(CGVector(dx: 0, dy: -dy / 2))
        // After a short press the text follows the finger, less the touch slop (10 pt on the iPhone,
        // about 12 pt slow and 17 pt at 300 pt/s on the iPad). The press must stay well under the
        // list's long press (UIKit's 0.5 s): a still finger for 0.5 s on a word selects it, and that
        // touch then never scrolls (as in iOS's own text views). A drag shorter than 100 pt moves at
        // 100 pt/s: at 300 pt/s one of 15–50 pt flung the list 70–180 pt on both simulators whatever
        // the press (0.2 or 0.5 s), the start or the final hold (0.5 or 1 s); at 100 pt/s it follows
        // the finger. Longer drags keep 300 pt/s, the speed the yardsticks were measured at.
        let velocity: CGFloat = abs(dy) < 100 ? 100 : 300
        start.press(
            forDuration: Self.dragPressSeconds, thenDragTo: start.withOffset(CGVector(dx: 0, dy: dy)),
            withVelocity: XCUIGestureVelocity(rawValue: velocity), thenHoldForDuration: hold ? 0.5 : 0)
    }

    /// `dragText`'s press before it moves: well under the long press's 0.5 s.
    private static let dragPressSeconds: TimeInterval = 0.2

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
        print(String(format: "ReaderSmokeUITests.flingAndCatch: %.0f pt/s just before the tap, the tap done %.0f ms later, ran on %.1f pt after it",
                     speed, tapped.timeIntervalSince(readBefore) * 1000, ranOn))
        XCTAssertLessThanOrEqual(ranOn, 1, "the tap stopped the list: it ran on by \(ranOn) pt")
    }

    /// The paragraphs' tops, read in one snapshot.
    private func rowTops(_ app: XCUIApplication) -> [String: CGFloat] {
        snapshotElements(app) { $0.hasPrefix("original_") }.mapValues { $0.frame.minY }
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

    // MARK: - Bars and sheets

    private func back(_ app: XCUIApplication) -> XCUIElement { app.buttons["reader:backButton"] }

    /// Shows the bars by a tap, so the next 3.5 s are theirs (bars already shown are hidden first:
    /// they might hide by themselves any moment).
    private func showBars(_ app: XCUIApplication) {
        hideBars(app)
        tapText(app)
        XCTAssertTrue(back(app).isThere(within: 3), "a tap shows the bars")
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
        XCTAssertTrue(sheet.isThere(within: 5), "the Display sheet's scroll view")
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
        XCTAssertTrue(app.buttons["theme_NIGHT"].isThere(within: 5))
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
        guard text.isThere(within: 5) else {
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
        XCTAssertTrue(first.isThere(within: 5) && second.isThere(within: 5), "chapter 2's paragraphs")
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

    /// Launches the app with `arguments`; its packs come from `packs` (by default none: see `noPacks`).
    private func launch(_ arguments: [String], packs: String = ReaderSmokeUITests.noPacks) -> XCUIApplication {
        let app = XCUIApplication()
        app.terminate()
        app.launchArguments = arguments + ["-debugPacks", packs]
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

    private func open(_ app: XCUIApplication, _ title: String, file: StaticString = #filePath, line: UInt = #line) {
        let card = card(app, title)
        XCTAssertTrue(card.isThere(within: 30), "no card for \(title)", file: file, line: line)
        // The card is in the tree under a reader being left, whose probe must not pass for the new one's.
        XCTAssertTrue(!probe(app).exists || waitForAbsence(probe(app), timeout: 5), "precondition: no reader is open",
                      file: file, line: line)
        card.tap()
        XCTAssertTrue(probe(app).isThere(within: 30), "\(title) opens", file: file, line: line)
    }

    private func waitForCards(_ app: XCUIApplication, _ titles: [String]) {
        for title in titles {
            XCTAssertTrue(card(app, title).isThere(within: 60), "no card for \(title)")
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
    private func screenshot(_ app: XCUIApplication, _ name: String, of element: XCUIElement? = nil) {
        let environment = ProcessInfo.processInfo.environment
        let device = UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone"
        let fullName = "reader-\(name)-\(device)-\(environment["MIRROLIT_APPEARANCE"] ?? "light")"
        let shot = element?.screenshot() ?? app.screenshot()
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

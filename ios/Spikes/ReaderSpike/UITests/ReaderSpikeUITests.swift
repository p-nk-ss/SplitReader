import XCTest

/// The reader-list checks of the Phase 0 spike: the brief's eight (tests 1–8) plus tests 9–13 added
/// in review. Run on an iPad simulator (side-by-side) and an iPhone simulator (stacked); tests 9, 10,
/// 12, 13 run on the iPad only, test 11 on the iPhone only. Pass `SPIKE_SWIFTUI=1` in the test environment to run them against the
/// pure-SwiftUI list (`-swiftui`) instead.
final class ReaderSpikeUITests: XCTestCase {
    /// The jump target `<P>`: chapter 25, paragraph 60, offset 37.
    private let target = "25:60:37"
    /// 5,000 paragraphs in 40 chapters → 125 per chapter; the last is 124.
    private let lastParagraphOfBook = "39:124:0"

    override func setUp() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
    }

    // MARK: - The eight checks

    func test1_jumpLandsExactly() {
        let app = launch(["-reset", "-instant", "-jump", target])
        waitSettled(app)
        assertPosition(app, equals: (25, 60, 37))
    }

    func test2_positionSurvivesLateTranslations() {
        let app = launch(["-reset", "-jump", target])
        for (i, sample) in sampleEverySecond(app, for: 12).enumerated() {
            XCTAssertEqual(paragraph(sample), "25:60", "sample \(i) was \(sample)")
            // Stricter than the brief: without the hold the list drifts ~28 pt inside 25:60 on
            // UICollectionView, which a paragraph-only check cannot see (FINDINGS.md, Step 4).
            let offset = Int(sample.split(separator: ":").last ?? "") ?? .min
            XCTAssertLessThanOrEqual(abs(offset - 37), 1, "sample \(i) offset was \(sample)")
        }
    }

    func test3_userScrollEndsTheHold() {
        let app = launch(["-reset", "-jump", target])
        list(app).swipeUp()
        Thread.sleep(forTimeInterval: 10)
        let first = position(app)
        Thread.sleep(forTimeInterval: 2)
        let second = position(app)
        XCTAssertNotEqual(paragraph(first), "25:60", "the hold snapped back after a swipe")
        XCTAssertEqual(first, second, "the list kept moving after the swipe ended")
    }

    func test4_relaunchRestores() {
        let app = launch(["-reset", "-jump", target])
        waitSettled(app)
        app.terminate()
        let again = launch([])
        waitSettled(again)
        assertPosition(again, equals: (25, 60, 37))
    }

    func test5_rotationKeepsTheParagraph() {
        let app = launch(["-reset", "-jump", target])
        waitSettled(app)
        // Rotate only once the jump's hold is over, so the hold cannot mask a rotation that loses
        // the paragraph (stricter than the brief; a rotation starts a hold of its own).
        waitHoldEnded(app)
        XCUIDevice.shared.orientation = .landscapeLeft
        waitSettled(app, afterChange: true)
        XCTAssertEqual(paragraph(position(app)), "25:60", "after rotating to landscape")
        waitHoldEnded(app)
        XCUIDevice.shared.orientation = .portrait
        waitSettled(app, afterChange: true)
        XCTAssertEqual(paragraph(position(app)), "25:60", "after rotating back to portrait")
        debug(app)
    }

    func test6_barsDoNotMoveThePosition() {
        let app = launch(["-reset", "-jump", target])
        waitSettled(app)
        // Once the jump's hold is over: within it the hold re-anchors and would hide a bar toggle
        // that moves the list (seen: a 400 pt shift passed while the hold ran).
        waitHoldEnded(app)
        let full = position(app)
        let before = paragraph(full)
        XCTAssertEqual(bars(app), "hidden")
        tapEmptySpace(app)
        XCTAssertEqual(bars(app), "shown", "the tap did not show the bars")
        XCTAssertEqual(paragraph(position(app)), before, "showing the bars moved \(full) to \(position(app))")
        tapEmptySpace(app)
        XCTAssertEqual(bars(app), "hidden", "the tap did not hide the bars")
        XCTAssertEqual(paragraph(position(app)), before, "hiding the bars moved \(full) to \(position(app))")
    }

    func test7_endOfListIsReachableAndHeld() {
        let app = launch(["-reset", "-jump", lastParagraphOfBook])
        for (i, sample) in sampleEverySecond(app, for: 12).enumerated() {
            XCTAssertEqual(sample.split(separator: ":").first, "39", "sample \(i) was \(sample)")
        }
    }

    func test8_wordTapReportsAWord() {
        let app = launch(["-reset", "-instant"])
        waitSettled(app)
        let first = paragraph(position(app)).split(separator: ":")
        let text = app.descendants(matching: .any)["p.\(first[0]).\(first[1])"]
        XCTAssertTrue(text.waitForExistence(timeout: 5), "no element for the first visible paragraph")
        let frame = text.frame
        // On the paragraph's first line, 40 % across: a justified full line holds a word there.
        text.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: frame.width * 0.4, dy: 10))
            .tap()
        let word = value(app, "spike.word").trimmingCharacters(in: .whitespaces)
        XCTAssertFalse(word.isEmpty, "no word reported")
        XCTAssertNotNil(word.range(of: "^[A-Za-z]+$", options: .regularExpression), "not a word: \(word)")
        XCTAssertEqual(bars(app), "hidden", "a word tap also toggled the bars")
    }

    // MARK: - Review round 1 (not part of the brief's eight)

    private var isPad: Bool { UIDevice.current.userInterfaceIdiom == .pad }

    /// A slow drag that ends with the finger held still, so the list does not fling.
    private func drag(_ app: XCUIApplication, fromY: CGFloat, toY: CGFloat) -> CGFloat {
        let l = list(app)
        let start = l.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: fromY))
        let end = l.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: toY))
        start.press(forDuration: 0.2, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.5)
        return end.screenPoint.y - start.screenPoint.y
    }

    private func waitLate(_ app: XCUIApplication, _ state: String, timeout: TimeInterval) -> Bool {
        let e = app.descendants(matching: .any)["spike.late"].firstMatch
        let done = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", state), object: e)
        return XCTWaiter().wait(for: [done], timeout: timeout) == .completed
    }

    /// An original-text element that stays on screen through the drag: the topmost one for a
    /// downward drag, the bottom-most one starting on screen for an upward drag.
    private func trackable(_ app: XCUIApplication, lowerHalf: Bool) -> XCUIElement {
        let frame = list(app).frame
        let texts = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'p.'")).allElementsBoundByIndex
            .filter { $0.frame.maxY > frame.minY && $0.frame.minY < frame.maxY - 40 }
            .sorted { $0.frame.minY < $1.frame.minY }
        XCTAssertFalse(texts.isEmpty, "no paragraph on screen")
        return lowerHalf ? texts[texts.count - 1] : texts[0]
    }

    /// Drags the list slowly; returns the tracked element, the finger travel, and the error: how far
    /// the tracked text moved minus how far the finger moved.
    private func measuredDrag(_ app: XCUIApplication, fromY: CGFloat, toY: CGFloat) -> (String, CGFloat, CGFloat) {
        let text = trackable(app, lowerHalf: toY < fromY)
        let id = text.identifier
        let y0 = text.frame.minY
        let moved = drag(app, fromY: fromY, toY: toY)
        Thread.sleep(forTimeInterval: 0.5)
        return (id, moved, (app.descendants(matching: .any)[id].firstMatch.frame.minY - y0) - moved)
    }

    /// The `-lateFor` paragraph straddles the top, is pending at the first sample and has arrived by the
    /// last; through the arrival both its on-screen text top (`frame.minY`, read by XCUITest, ±1 pt) and
    /// the app-reported position (±1) stay put.
    private func checkTopRowGrowsInPlace(_ app: XCUIApplication, _ para: String, seconds: Int) {
        let el = app.descendants(matching: .any)["p." + para.replacingOccurrences(of: ":", with: ".")].firstMatch
        XCTAssertTrue(el.exists, "no element for \(para)")
        let lateAtStart = value(app, "spike.late")
        let start = position(app)
        let y0 = el.frame.minY
        let samples = sampleEverySecond(app, for: seconds)
        let y1 = el.frame.minY
        let lateAtEnd = value(app, "spike.late")
        debug(app, "start=\(start) late: \(lateAtStart) -> \(lateAtEnd) textTop: \(y0) -> \(y1)")
        XCTAssertEqual(lateAtStart, "pending", "\(para)'s translation arrived before sampling began")
        XCTAssertEqual(lateAtEnd, "arrived", "\(para)'s translation did not arrive while sampling")
        XCTAssertEqual(paragraph(start), para, "\(para) is not the top paragraph: \(start)")
        XCTAssertLessThanOrEqual(abs(y1 - y0), 1, "\(para)'s text moved on screen: \(y0) -> \(y1)")
        let s = start.split(separator: ":").compactMap { Int($0) }
        for (i, sample) in samples.enumerated() {
            let p = sample.split(separator: ":").compactMap { Int($0) }
            XCTAssertEqual(Array(p.prefix(2)), Array(s.prefix(2)), "sample \(i): \(start) became \(sample)")
            XCTAssertLessThanOrEqual(abs((p.last ?? 0) - (s.last ?? 0)), 1, "sample \(i): \(start) became \(sample)")
        }
    }

    /// Side by side, the anchor set when the jump's hold expires (`rest = hold target`): 25:60 straddles
    /// the top at offset 37 (52-character original, 138-character translation); with `-instant` every
    /// other row is final; 25:60's translation lands 14 s after it appears, after the 10 s hold.
    func test9_anchorAfterHoldExpiryKeepsAGrowingTopRowStill() throws {
        try XCTSkipUnless(isPad, "side-by-side (regular width) only")
        let app = launch(["-reset", "-instant", "-lateFor", "25:60:14", "-jump", target])
        waitHoldEnded(app)
        checkTopRowGrowsInPlace(app, "25:60", seconds: 8)
    }

    /// Side by side, the anchor set when a user scroll ends (`rest = currentPosition()`), the reading
    /// case: after the hold, one slow drag (finger held, lifted without a fling) brings 25:63
    /// (135 → 327 characters) to straddle the top about 30 pt into its row; its translation lands 18 s
    /// after launch, inside the 12 s sampled after the drag.
    func test13_anchorAfterUserScrollKeepsAGrowingTopRowStill() throws {
        try XCTSkipUnless(isPad, "side-by-side (regular width) only")
        let app = launch(["-reset", "-instant", "-lateFor", "25:63:18", "-jump", target])
        waitHoldEnded(app)
        let el = app.descendants(matching: .any)["p.25.63"].firstMatch
        XCTAssertTrue(el.exists, "25:63 is not on screen after the jump")
        let top = list(app).frame.minY
        // Content to move so the text top lands 22 pt above the list top (row top ≈ 30 pt above),
        // plus ~16 pt touch slop the content lags the finger by (test 10).
        let move = el.frame.minY - (top - 22) + 16
        let start = list(app).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.92))
        start.press(forDuration: 0.2, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -move)),
                    withVelocity: .slow, thenHoldForDuration: 0.5)
        Thread.sleep(forTimeInterval: 0.5)
        checkTopRowGrowsInPlace(app, "25:63", seconds: 12)
    }

    /// Side by side: after a far jump the rows above the top are assumed (not checked) to be still at
    /// their 160 pt estimate. Dragging down into them must move the text with the finger. Then dragging
    /// back up over the rows just passed (assumed measured by then) is the control.
    func test10_scrollingBackIntoEstimatedRows() throws {
        try XCTSkipUnless(isPad, "side-by-side (regular width) only")
        let app = launch(["-reset", "-instant", "-jump", target])
        waitSettled(app)
        waitHoldEnded(app)
        var report: [String] = []
        var into: [CGFloat] = [], back: [CGFloat] = []
        let drags: [(CGFloat, CGFloat)] = Array(repeating: (0.3, 0.6), count: 4) + Array(repeating: (0.6, 0.3), count: 4)
        for (i, (from, to)) in drags.enumerated() {
            let (id, moved, error) = measuredDrag(app, fromY: from, toY: to)
            report.append(String(format: "%@ %@ finger=%.0f error=%.1f", i < 4 ? "into" : "back", id, moved, error))
            if i < 4 { into.append(error) } else { back.append(error) }
        }
        debug(app, report.joined(separator: " | "))
        // The text lags the finger by the pan recognizer's touch slop (measured 12–16 pt): a downward
        // drag gives an error in [-20, 0], an upward one [0, 20]. Signed, so a push in the finger's
        // direction (as a row corrected from its estimate would give) fails instead of hiding inside abs().
        XCTAssertTrue(back.allSatisfy { (0...20).contains($0) }, "control drags over measured rows: \(report)")
        XCTAssertTrue(into.allSatisfy { (-20...0).contains($0) }, "drags into estimated rows: \(report)")
    }

    /// Stacked: the translation pane follows the original pane — same paragraph, same offset — also
    /// while its top row (25:60) grows from the placeholder to the full translation (4 s after it
    /// appears, inside the sampled 12 s; `-instant` for every other row).
    func test11_stackedPanesShowTheSameParagraph() throws {
        try XCTSkipIf(isPad, "stacked (compact width) only")
        let app = launch(["-reset", "-instant", "-lateFor", "25:60:4", "-jump", target])
        let lateAtStart = value(app, "spike.late")
        var samples: [String] = []
        let startAt = Date()
        for i in 0..<12 {
            let wait = startAt.addingTimeInterval(Double(i + 1)).timeIntervalSinceNow
            if wait > 0 { Thread.sleep(forTimeInterval: wait) }
            samples.append(value(app, "spike.position2") + "|" + position(app))
        }
        let lateAtEnd = value(app, "spike.late")
        debug(app, "position2|position samples=\(samples.joined(separator: ",")) late: \(lateAtStart) -> \(lateAtEnd)")
        XCTAssertEqual(lateAtStart, "pending", "25:60's translation arrived before sampling began")
        XCTAssertEqual(lateAtEnd, "arrived", "25:60's translation did not arrive while sampling")
        for (i, sample) in samples.enumerated() {
            let pair = sample.split(separator: "|").map(String.init)
            XCTAssertEqual(paragraph(pair[0]), "25:60", "translation pane sample \(i) was \(sample)")
            // The follower keeps the original's offset into the same paragraph.
            let o2 = Int(pair[0].split(separator: ":").last ?? "") ?? .min
            let o1 = Int(pair[1].split(separator: ":").last ?? "") ?? .max
            XCTAssertLessThanOrEqual(abs(o2 - o1), 1, "sample \(i): translation|original = \(sample)")
        }
    }

    /// Side by side: 25:60 is laid out with its one-line placeholder, then scrolled off the top before
    /// its translation lands (12 s after launch); its row is assumed (not checked) to keep a stale cached
    /// height. Scrolling back down to it must still move the text with the finger. The "stays put at rest
    /// after the arrival" check is vacuous: an off-screen arrival triggers no layout.
    func test12_scrollingBackIntoARowThatGrewOffScreen() throws {
        try XCTSkipUnless(isPad, "side-by-side (regular width) only")
        let app = launch(["-reset", "-instant", "-lateFor", "25:60:12", "-jump", target])
        _ = drag(app, fromY: 0.85, toY: 0.15)
        _ = drag(app, fromY: 0.85, toY: 0.15)
        let leftTop = position(app)
        XCTAssertEqual(value(app, "spike.late"), "pending", "25:60's translation arrived before it left the screen")
        XCTAssertTrue(waitLate(app, "arrived", timeout: 16), "25:60's translation never arrived")
        let restSamples = sampleEverySecond(app, for: 2)
        var report: [String] = []
        var errors: [CGFloat] = []
        var sawRow = false
        for _ in 0..<7 {
            let (id, moved, error) = measuredDrag(app, fromY: 0.3, toY: 0.6)
            let rowOnScreen = app.descendants(matching: .any)["p.25.60"].exists
            sawRow = sawRow || rowOnScreen
            report.append(String(format: "%@ finger=%.0f error=%.1f 25:60=%@ pos=%@", id, moved, error,
                                 rowOnScreen ? "on" : "off", position(app)))
            errors.append(error)
        }
        debug(app, "leftTop=\(leftTop) rest=\(restSamples) | " + report.joined(separator: " | "))
        XCTAssertEqual(Set(restSamples).count, 1, "the list moved at rest after the arrival: \(restSamples)")
        XCTAssertTrue(sawRow, "never scrolled back to 25:60: \(report)")
        XCTAssertTrue(errors.allSatisfy { (-20...0).contains($0) }, "scrolling back into the grown row: \(report)")
    }

    // MARK: - Helpers

    private func launch(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        var args = arguments
        if ProcessInfo.processInfo.environment["SPIKE_SWIFTUI"] == "1" { args.append("-swiftui") }
        // Seen-failing runs only: TEST_RUNNER_SPIKE_NO_ANCHOR=1 turns the rest anchor off.
        if ProcessInfo.processInfo.environment["SPIKE_NO_ANCHOR"] == "1" { args.append("-noRestAnchor") }
        app.launchArguments = args
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["spike.position"].waitForExistence(timeout: 10))
        return app
    }

    private func list(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)["spike.list"].firstMatch
    }

    private func value(_ app: XCUIApplication, _ id: String) -> String {
        app.descendants(matching: .any)[id].firstMatch.label
    }

    private func position(_ app: XCUIApplication) -> String { value(app, "spike.position") }
    private func bars(_ app: XCUIApplication) -> String { value(app, "spike.bars") }

    private func paragraph(_ position: String) -> String {
        position.split(separator: ":").prefix(2).joined(separator: ":")
    }

    /// `afterChange`: something just changed (rotation), so give the app a moment to notice the rows
    /// it now shows before trusting `spike.settled`.
    private func waitSettled(_ app: XCUIApplication, afterChange: Bool = false) {
        if afterChange { Thread.sleep(forTimeInterval: 1.5) }
        XCTAssertTrue(app.descendants(matching: .any)["spike.settled"].waitForExistence(timeout: 15),
                      "never settled")
    }

    private func waitHoldEnded(_ app: XCUIApplication) {
        let holding = app.descendants(matching: .any)["spike.holding"]
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: holding)
        XCTAssertEqual(XCTWaiter().wait(for: [gone], timeout: 12), .completed, "the hold never ended")
    }

    private func sampleEverySecond(_ app: XCUIApplication, for seconds: Int) -> [String] {
        let start = Date()
        var samples: [String] = []
        for i in 0..<seconds {
            let due = start.addingTimeInterval(Double(i + 1))
            let wait = due.timeIntervalSinceNow
            if wait > 0 { Thread.sleep(forTimeInterval: wait) }
            samples.append(position(app))
        }
        debug(app, "samples=\(samples.joined(separator: ","))")
        return samples
    }

    /// What the app's jump/hold corrected — data for FINDINGS.md, asserts nothing.
    private func debug(_ app: XCUIApplication, _ extra: String = "") {
        print("SPIKE-DEBUG \(self.name) \(value(app, "spike.debug")) pos=\(position(app)) \(extra)")
    }

    private func assertPosition(_ app: XCUIApplication, equals expected: (Int, Int, Int),
                                file: StaticString = #filePath, line: UInt = #line) {
        let now = position(app)
        let parts = now.split(separator: ":").compactMap { Int($0) }
        XCTAssertEqual(parts.count, 3, "bad position \(now)", file: file, line: line)
        guard parts.count == 3 else { return }
        XCTAssertEqual(parts[0], expected.0, "chapter of \(now)", file: file, line: line)
        XCTAssertEqual(parts[1], expected.1, "paragraph of \(now)", file: file, line: line)
        XCTAssertLessThanOrEqual(abs(parts[2] - expected.2), 1, "offset of \(now)", file: file, line: line)
    }

    /// A tap in the list's left margin: no text there, so it toggles the bars.
    private func tapEmptySpace(_ app: XCUIApplication) {
        list(app).coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 4, dy: 120)).tap()
        Thread.sleep(forTimeInterval: 0.5)
    }
}

/// Extra check (not one of the eight): rotation after the reader has scrolled, so the rows above
/// the top have real (measured) heights rather than estimates.
final class ReaderSpikeExtra: XCTestCase {
    func testRotationAfterScrollingKeepsTheParagraph() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-reset", "-instant", "-jump", "25:40:0"]
        app.launch()
        let list = app.descendants(matching: .any)["spike.list"].firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 10))
        for _ in 0..<4 {
            list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8))
                .press(forDuration: 0.05, thenDragTo: list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)))
        }
        Thread.sleep(forTimeInterval: 2)
        let pos = app.descendants(matching: .any)["spike.position"].firstMatch
        let before = pos.label.split(separator: ":").prefix(2).joined(separator: ":")
        XCUIDevice.shared.orientation = .landscapeLeft
        Thread.sleep(forTimeInterval: 3)
        let after = pos.label
        print("SPIKE-DEBUG rotation-after-scroll before=\(before) after=\(after)")
        XCTAssertEqual(after.split(separator: ":").prefix(2).joined(separator: ":"), before)
        XCUIDevice.shared.orientation = .portrait
    }
}

/// Step 5 measurements — not one of the eight checks. Run alone:
/// `-only-testing:ReaderSpikeUITests/ReaderSpikeMeasure`.
final class ReaderSpikeMeasure: XCTestCase {
    func testFlingThrough500Rows() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-reset", "-measure"]
        app.launch()
        let list = app.descendants(matching: .any)["spike.list"].firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 10))
        let metrics = app.descendants(matching: .any)["spike.metrics"].firstMatch
        var flings = 0
        while flings < 60 {
            list.swipeUp(velocity: .fast)
            flings += 1
            let row = Int(metrics.label.split(separator: " ").first { $0.hasPrefix("row=") }?
                .dropFirst(4) ?? "0") ?? 0
            if row >= 500 { break }
        }
        Thread.sleep(forTimeInterval: 2)
        let result = metrics.label
        print("SPIKE-METRICS swipes flings=\(flings) \(result)")
    }

    /// The app scrolls itself at 5,000 pt/s from paragraph 0 to 500 (`-autofling`).
    func testAutoFlingThrough500Paragraphs() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-reset", "-measure", "-autofling"]
        app.launch()
        let metrics = app.descendants(matching: .any)["spike.metrics"].firstMatch
        let done = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label ENDSWITH ' done'"), object: metrics)
        XCTAssertEqual(XCTWaiter().wait(for: [done], timeout: 180), .completed, "never reached 500: \(metrics.label)")
        print("SPIKE-METRICS autofling \(metrics.label)")
    }
}

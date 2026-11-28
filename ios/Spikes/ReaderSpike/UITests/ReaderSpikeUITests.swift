import XCTest

/// The eight reader-list checks of the Phase 0 spike. Run on an iPad simulator (side-by-side) and an
/// iPhone simulator (stacked). Pass `SPIKE_SWIFTUI=1` in the test environment to run them against the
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

    private func arrivals(_ app: XCUIApplication) -> Int {
        let label = value(app, "spike.debug")
        guard let r = label.range(of: "arrivals=") else { return -1 }
        return Int(label[r.upperBound...].prefix { $0.isNumber }) ?? -1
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

    /// Side by side: after the hold is over, a drag brings new rows on screen whose translations
    /// arrive 0.2–8 s later and grow those rows. The text at the top must not move.
    func test9_readingWithoutAHoldKeepsTheTextStill() throws {
        try XCTSkipUnless(isPad, "side-by-side (regular width) only")
        // -lateMin 5: rows the drags bring on screen are still waiting when sampling starts.
        let app = launch(["-reset", "-lateMin", "5", "-jump", target])
        waitSettled(app)
        waitHoldEnded(app)
        let before = arrivals(app)
        // Two long drags: one of ~460 pt stayed inside rows already displayed (no new arrivals).
        _ = drag(app, fromY: 0.85, toY: 0.15)
        _ = drag(app, fromY: 0.85, toY: 0.15)
        let pendingAfterDrag = !app.descendants(matching: .any)["spike.settled"].exists
        let start = position(app)
        let samples = sampleEverySecond(app, for: 12)
        let during = arrivals(app) - before
        debug(app, "start=\(start) pendingAfterDrag=\(pendingAfterDrag) arrivalsAfterDrag=\(during)")
        XCTAssertTrue(pendingAfterDrag, "the drag brought no row with a pending translation")
        XCTAssertGreaterThan(during, 0, "no translation arrived while sampling")
        let s = start.split(separator: ":").compactMap { Int($0) }
        for (i, sample) in samples.enumerated() {
            let p = sample.split(separator: ":").compactMap { Int($0) }
            XCTAssertEqual(Array(p.prefix(2)), Array(s.prefix(2)), "sample \(i): \(start) became \(sample)")
            XCTAssertLessThanOrEqual(abs((p.last ?? 0) - (s.last ?? 0)), 1, "sample \(i): \(start) became \(sample)")
        }
    }

    /// Side by side: after a far jump the rows above the top are still at their 160 pt estimate.
    /// Dragging down into them must move the text with the finger. Then dragging back up over rows
    /// now measured is the control.
    func test10_scrollingBackIntoEstimatedRows() throws {
        try XCTSkipUnless(isPad, "side-by-side (regular width) only")
        let app = launch(["-reset", "-instant", "-jump", target])
        waitSettled(app)
        waitHoldEnded(app)
        var report: [String] = []
        var worst: (into: CGFloat, back: CGFloat) = (0, 0)
        let drags: [(CGFloat, CGFloat)] = Array(repeating: (0.3, 0.6), count: 4) + Array(repeating: (0.6, 0.3), count: 4)
        for (i, (from, to)) in drags.enumerated() {
            // Track a paragraph that stays on screen: in the upper half for a downward drag, the
            // lower half for an upward one.
            let text = trackable(app, lowerHalf: to < from)
            let id = text.identifier
            let y0 = text.frame.minY
            let moved = drag(app, fromY: from, toY: to)
            Thread.sleep(forTimeInterval: 0.5)
            let error = (app.descendants(matching: .any)[id].firstMatch.frame.minY - y0) - moved
            report.append(String(format: "%@ %@ finger=%.0f error=%.1f", i < 4 ? "into" : "back", id, moved, error))
            if i < 4 { worst.into = max(worst.into, abs(error)) } else { worst.back = max(worst.back, abs(error)) }
        }
        debug(app, report.joined(separator: " | "))
        // Every drag lags the finger by the pan recognizer's touch slop (measured 15.9–16.4 pt, both
        // directions, also over measured rows). A row corrected from its 160 pt estimate would show
        // up as tens to hundreds of points more, so: slop ≤ 20, and drags into estimated rows no
        // worse than the control + 2 pt.
        XCTAssertLessThanOrEqual(worst.back, 20, "control drags over measured rows: \(report)")
        XCTAssertLessThanOrEqual(worst.into, worst.back + 2, "drags into estimated rows: \(report)")
    }

    /// Stacked: the translation pane's top paragraph is the original pane's, also while its rows grow
    /// from a one-line placeholder to the full translation.
    func test11_stackedPanesShowTheSameParagraph() throws {
        try XCTSkipIf(isPad, "stacked (compact width) only")
        // Sampled from launch, not after settling: the translation rows grow (placeholder → full
        // text, 0.2–8 s) during these 12 s, which is what this checks.
        let app = launch(["-reset", "-jump", target])
        let before = arrivals(app)
        var samples: [String] = []
        let startAt = Date()
        for i in 0..<12 {
            let wait = startAt.addingTimeInterval(Double(i + 1)).timeIntervalSinceNow
            if wait > 0 { Thread.sleep(forTimeInterval: wait) }
            samples.append(value(app, "spike.position2"))
        }
        let during = arrivals(app) - before
        debug(app, "position2 samples=\(samples.joined(separator: ",")) arrivalsWhileSampling=\(during)")
        XCTAssertGreaterThan(during, 0, "no translation arrived while sampling")
        for (i, sample) in samples.enumerated() {
            XCTAssertEqual(paragraph(sample), "25:60", "translation pane sample \(i) was \(sample)")
        }
        waitSettled(app)
        XCTAssertEqual(paragraph(value(app, "spike.position2")), "25:60", "translation pane after settling")
    }

    // MARK: - Helpers

    private func launch(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        var args = arguments
        if ProcessInfo.processInfo.environment["SPIKE_SWIFTUI"] == "1" { args.append("-swiftui") }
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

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

import XCTest

/// The reader's place: what the probe reports, and whether the screen agrees with it.
extension ReaderSmokeTestCase {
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
    func paragraphOrdinal(_ place: Place) -> Int {
        Self.novelChapterSizes.prefix(place.chapter).reduce(0, +) + place.paragraph
    }

    func probe(_ app: XCUIApplication) -> XCUIElement { element(app, "reader_position") }

    func position(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) -> Place {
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
    func settledPosition(_ app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) -> Place {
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

    /// The list's top edge: the window's safe-area top (the list fills the safe area). Read from
    /// the window's status bar height through the probe, which sits at the list's top-left corner.
    func topOfList(_ app: XCUIApplication) -> CGFloat { probe(app).frame.minY }

    /// The screen agrees with the reported place: paragraph `place` is laid out with its row's top
    /// `place.offset` points above the list's top edge (the text view is `TextBlockView.inkOutset`,
    /// 4 pt, larger than its row's text on every side; ±1.5 pt for rounding). A chapter's start (paragraph
    /// 0, offset 0) is also the place reported with that chapter's masthead on top, however far it is
    /// scrolled: then the masthead must be at the list's top edge, the paragraph somewhere below it.
    func assertOnTop(
        _ app: XCUIApplication, _ place: Place, _ what: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        let text = element(app, "original_\(place.chapter)_\(place.paragraph)")
        guard text.isThere(within: 5) else {
            return XCTFail("\(what): the probe says \(place), but that paragraph is not on screen", file: file, line: line)
        }
        let rowTop = text.frame.minY + 4
        let top = topOfList(app)
        if place.paragraph == 0, place.offset == 0, rowTop > top + 1.5 {
            let masthead = element(app, "masthead_\(place.chapter)")
            if masthead.exists, masthead.frame.minY <= top + 1.5, masthead.frame.maxY > top { return }
        }
        let expected = top - CGFloat(place.offset)
        XCTAssertEqual(rowTop, expected, accuracy: 1.5,
                       "\(what): the probe says \(place), but that paragraph's top is at \(rowTop), not \(expected)",
                       file: file, line: line)
    }

    func onScreen(_ app: XCUIApplication, _ element: XCUIElement) -> Bool {
        element.exists && app.windows.firstMatch.frame.intersects(element.frame)
    }

    /// The paragraphs' tops, read in one snapshot.
    func rowTops(_ app: XCUIApplication) -> [String: CGFloat] {
        snapshotElements(app) { $0.hasPrefix("original_") }.mapValues { $0.frame.minY }
    }
}

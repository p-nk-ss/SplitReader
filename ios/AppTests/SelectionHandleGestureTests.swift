import MirrolitCore
import Testing
import UIKit
import UIKit.UIGestureRecognizerSubclass
@testable import Mirrolit

/// Plan 2D Task 5: the selection's handles drag to word boundaries. The drag is driven through its
/// seam `handleDragged(_:at:)` (ruling P4; no synthetic touches exist), the recognizer's delivery
/// by its relations; expected places come from a TextKit stack of the tests' own
/// (`TextSelectionGeometryTests.Oracle`), expected boundaries from the words of the text.
@MainActor
struct SelectionHandleGestureTests {
    typealias Geometry = TextSelectionGeometryTests

    /// Twenty-six plain words, twice: no punctuation, so a word's snapped end is its last letter.
    static let alphabet = (0..<2).map { _ in
        "alpha bravo charlie delta echo foxtrot golf hotel india juliet kilo lima mike november oscar papa quebec romeo sierra tango uniform victor whiskey xray yankee zulu"
    }.joined(separator: " ")

    /// A list whose chapter 0 is `paragraphs`, the selection put in paragraph `paragraph`, and what
    /// the list reported.
    @MainActor
    final class Fixture {
        let h: ReaderListHarness
        let paragraph: Int
        let text: String
        var drags: [(start: Int, end: Int)] = []
        var ends = 0
        var pressed = 0
        /// When set, the test plays the selection's owner: each report becomes the selection.
        var owner = false

        init(
            _ paragraphs: [String], paragraph: Int = 1, translation: Bool = false, language: String = "en",
            size: CGSize = ReaderListHarness.phone, clock: (any ReaderListClock)? = nil
        ) async {
            if let clock {
                let book = makeBook([("One", paragraphs, [])])
                h = ReaderListHarness(
                    content: await Geometry.content(book), size: size,
                    translation: translation ? TwoColumnRowTests.snapshot(book) : .off, sourceLanguage: language,
                    clock: clock)
            } else {
                (h, _, _) = await Geometry.open(
                    paragraphs, paragraph: paragraph, translation: translation, size: size, language: language)
            }
            self.paragraph = paragraph
            text = paragraphs[paragraph]
            c.onSelectionDrag = { [unowned self] s, e in
                drags.append((s, e))
                if owner { select(s..<e) }
            }
            c.onSelectionDragEnd = { [unowned self] in ends += 1 }
            c.onWordPressed = { [unowned self] _, _, _ in pressed += 1 }
        }

        var c: ReaderListController { h.controller }
        var item: Int { c.content.index.itemIndexOf(chapter: 0, paragraph: paragraph) }
        var cell: ParagraphCell { c.collectionView.cellForItem(at: IndexPath(item: item, section: 0)) as! ParagraphCell }
        var words: [Range<Int>] { Geometry.words(text) }

        func select(_ range: Range<Int>) {
            c.setSelection(ListSelection(chapter: 0, paragraph: paragraph, range: range))
        }

        /// The handles' dot centres, in the list's coordinates.
        func centres() throws -> (start: CGPoint, end: CGPoint) {
            let cell = cell
            let centres = try #require(cell.handleCentres())
            return (cell.convert(centres.start, to: h.list), cell.convert(centres.end, to: h.list))
        }

        /// The centre of the original's character `index`, in the list's coordinates.
        func point(of index: Int) -> CGPoint {
            let cell = cell
            let box = Geometry.Oracle(cell.textBlock).box(index)
            return cell.convert(Geometry.inCell(cell, Geometry.centre(box)), to: h.list)
        }

        /// The handle `side` caught at its dot's centre, the finger moved in steps of at most 1 pt so
        /// that the point the end is read from (lifted from the finger by the catch) goes from that end
        /// to `target` (the list's coordinates); then `end`, if any. Returns the number of moves.
        @discardableResult
        func drag(
            _ side: ReaderListController.HandleDrag.Side, to target: CGPoint,
            end: UIGestureRecognizer.State? = .ended
        ) throws -> Int {
            let centre = side == .start ? try centres().start : try centres().end
            let carets = try #require(cell.selectionCarets())
            let from = cell.convert(side == .start ? carets.start : carets.end, to: h.list)
            let finger = CGPoint(x: target.x - from.x + centre.x, y: target.y - from.y + centre.y)
            c.handleDragged(.began, at: centre)
            let steps = Int(max(abs(finger.x - centre.x), abs(finger.y - centre.y)).rounded(.up))
            for i in 0...max(steps, 1) {
                let t = CGFloat(i) / CGFloat(max(steps, 1))
                c.handleDragged(.changed, at: CGPoint(x: centre.x + t * (finger.x - centre.x), y: centre.y + t * (finger.y - centre.y)))
            }
            if let end { c.handleDragged(end, at: finger) }
            return steps + 1
        }

        /// The centre of the second letter of a word at least 60 pt from both handles' dots.
        func away() throws -> CGPoint {
            let centres = try centres()
            let far = words.lazy.map { self.point(of: $0.lowerBound + 1) }.first { p in
                [centres.start, centres.end].allSatisfy { hypot(p.x - $0.x, p.y - $0.y) > 60 }
            }
            return try #require(far)
        }

        /// The line (by the oracle) that character `index` is on.
        func line(of index: Int) -> Int {
            let oracle = Geometry.Oracle(cell.textBlock)
            let glyph = oracle.layout.glyphIndexForCharacter(at: index)
            return oracle.lines.firstIndex { NSLocationInRange(glyph, $0.glyphs) } ?? -1
        }

        func close() { h.close() }
    }

    static func noRepeats(_ drags: [(start: Int, end: Int)]) -> Bool {
        zip(drags, drags.dropFirst()).allSatisfy { $0.0 != $1.0 || $0.1 != $1.1 }
    }

    // MARK: Android's SelectionHandleGestureTest

    @Test("a tap on a handle keeps the selection and its popup")
    func aTapOnAHandleKeepsTheSelectionAndItsPopup() async throws {
        let f = await Fixture(["Intro.", Self.alphabet])
        defer { f.close() }
        f.select(f.words[2])
        // Android's "must not select a word" has no seam here: a tap never reaches the long press's
        // action, and the handle's seam cannot call it. What can fail is the tap's own seam.
        for centre in [try f.centres().start, try f.centres().end] {
            // UIKit's tap would be prevented by the handle's begun drag; were it delivered, it is not the list's.
            #expect(f.c.handleReceives(at: centre))
            f.c.tapped(at: centre)
            #expect(f.h.taps == 0, "a tap must not reach the paragraph (it dismisses the popup)")
            // The tap as the handle sees it: a begin and a release, which ends the drag (Kotlin's `finally`).
            f.c.handleDragged(.began, at: centre)
            f.c.handleDragged(.ended, at: centre)
        }
        #expect(f.ends == 2)
    }

    @Test("a still press on a handle does not re-select a word or request a translation")
    func aStillPressOnAHandleDoesNotReselectAWordOrRequestATranslation() async throws {
        let f = await Fixture(["Intro.", Self.alphabet])
        defer { f.close() }
        f.select(f.words[2])
        for centre in [try f.centres().start, try f.centres().end] {
            // The long press never receives a touch on a handle.
            #expect(!f.c.receives(f.c.longPressRecognizer, at: centre))
            #expect(f.c.receives(f.c.handleRecognizer, at: centre))
            f.c.handleDragged(.began, at: centre)
            for _ in 0..<5 { f.c.handleDragged(.changed, at: centre) }  // a finger held still
            f.c.handleDragged(.ended, at: centre)
        }
        // Not re-selecting is the long press not receiving the touch (above); no seam here can call
        // `onWordPressed` or `onTap`, so Android's two counts are not repeated.
        #expect(f.drags.isEmpty, "nothing moved")
    }

    @Test("dragging a handle still moves the selection")
    func draggingAHandleStillMovesTheSelection() async throws {
        let f = await Fixture(["Intro.", Self.alphabet])
        defer { f.close() }
        f.select(0..<5)  // "alpha"
        try f.drag(.start, to: CGPoint(x: f.h.list.bounds.width - 4, y: f.point(of: 0).y))
        #expect(!f.drags.isEmpty, "drag moved the start handle")
        #expect(f.ends == 1, "one release")
    }

    @Test("a tap on the paragraph away from the handles still reaches it")
    func aTapOnTheParagraphAwayFromTheHandlesStillReachesIt() async throws {
        let f = await Fixture(["Intro.", Self.alphabet])
        defer { f.close() }
        f.select(0..<5)
        let away = try f.away()
        #expect(!f.c.handleReceives(at: away))
        f.c.tapped(at: away)
        #expect(f.h.taps == 1)
    }

    @Test("a long press away from the handles still selects a word")
    func aLongPressAwayFromTheHandlesStillSelectsAWord() async throws {
        let f = await Fixture(["Intro.", Self.alphabet])
        defer { f.close() }
        f.select(0..<5)
        let away = try f.away()
        #expect(f.c.receives(f.c.longPressRecognizer, at: away))
        #expect(!f.c.receives(f.c.handleRecognizer, at: away))
        f.c.longPressed(.began, at: away)
        f.c.longPressed(.ended, at: away)
        #expect(f.pressed == 1)
    }

    // MARK: The drag

    @Test("dragging the end handle right by two words reports each snapped end once per change: past the space, the next word's end, past the next space, the word after's end")
    func endHandleRightByTwoWords() async throws {
        let f = await Fixture(["Intro.", Self.alphabet])
        defer { f.close() }
        f.owner = true
        let w = f.words
        let k = 2  // charlie, delta, echo
        try #require(f.line(of: w[k].lowerBound) == f.line(of: w[k + 2].upperBound))
        f.select(w[k])
        let moves = try f.drag(.end, to: f.point(of: w[k + 2].lowerBound + 2))
        let expected = [w[k + 1].lowerBound, w[k + 1].upperBound, w[k + 2].lowerBound, w[k + 2].upperBound]
        #expect(f.drags.map(\.end) == expected, "\(f.drags) over \(moves) moves")
        #expect(f.drags.allSatisfy { $0.start == w[k].lowerBound })
        #expect(f.ends == 1)
        #expect(f.c.selection?.range == w[k].lowerBound..<w[k + 2].upperBound)
    }

    @Test("the start handle dragged left by a word snaps to that word's start")
    func startHandleLeft() async throws {
        let f = await Fixture(["Intro.", Self.alphabet])
        defer { f.close() }
        let w = f.words
        f.select(w[3])
        try f.drag(.start, to: f.point(of: w[2].lowerBound + 3))
        #expect(f.drags.last.map { [$0.start, $0.end] } == [w[2].lowerBound, w[3].upperBound], "\(f.drags)")
        #expect(Self.noRepeats(f.drags))
    }

    @Test("a handle dragged past the other end keeps one whole character: the end left of the start, the start right of the end; a letter with its combining mark counts as one")
    func keepsOneCharacter() async throws {
        let f = await Fixture(["Intro.", Self.alphabet])
        defer { f.close() }
        let w = f.words
        f.select(w[3])
        try f.drag(.end, to: CGPoint(x: 1, y: f.point(of: w[3].lowerBound).y))
        #expect(f.drags.last.map { [$0.start, $0.end] } == [w[3].lowerBound, w[3].lowerBound + 1], "\(f.drags)")
        #expect(Self.noRepeats(f.drags))
        f.drags = []
        try f.drag(.start, to: CGPoint(x: f.h.list.bounds.width - 1, y: f.point(of: w[3].lowerBound).y))
        #expect(f.drags.last.map { [$0.start, $0.end] } == [w[3].upperBound - 1, w[3].upperBound], "\(f.drags)")

        let accented = "Une e\u{301}cole tre\u{300}s belle et grande ici"
        let g = await Fixture(["Intro.", accented], language: "fr")
        defer { g.close() }
        let word = g.words[1]  // "école" with e + U+0301
        g.select(word)
        try g.drag(.end, to: CGPoint(x: 1, y: g.point(of: word.lowerBound).y))
        #expect(g.drags.last.map { [$0.start, $0.end] } == [word.lowerBound, word.lowerBound + 2], "\(g.drags)")
        g.drags = []
        let tres = g.words[2]  // "très" ends with s; its è is e + U+0300 inside
        g.select(tres)
        try g.drag(.start, to: CGPoint(x: g.h.list.bounds.width - 1, y: g.point(of: tres.lowerBound).y))
        #expect(g.drags.last.map { [$0.start, $0.end] } == [tres.upperBound - 1, tres.upperBound], "\(g.drags)")
    }

    @Test("a drag below the paragraph clamps to its last line's end, one above it to its first line's start; every report stays in the paragraph")
    func dragOutsideClamps() async throws {
        let f = await Fixture(["Intro.", Self.alphabet, "Next one.", "And more."])
        defer { f.close() }
        let w = f.words
        let length = (f.text as NSString).length
        f.select(w[4])
        let frame = f.cell.frame
        try f.drag(.end, to: CGPoint(x: f.h.list.bounds.width - 1, y: frame.maxY + 300))
        #expect(f.drags.last.map { [$0.start, $0.end] } == [w[4].lowerBound, length], "\(f.drags)")
        #expect(f.drags.allSatisfy { 0 <= $0.start && $0.start < $0.end && $0.end <= length })
        #expect(Self.noRepeats(f.drags))
        f.drags = []
        try f.drag(.start, to: CGPoint(x: 1, y: frame.minY - 300))
        #expect(f.drags.last.map { [$0.start, $0.end] } == [0, w[4].upperBound], "\(f.drags)")
        #expect(f.drags.allSatisfy { 0 <= $0.start && $0.start < $0.end && $0.end <= length })
        // In the margin beside a line: that line's end (the end handle) or start (the start handle).
        f.drags = []
        let lastOfFirstLine = try #require(w.last { f.line(of: $0.lowerBound) == f.line(of: w[4].lowerBound) })
        try f.drag(.end, to: CGPoint(x: f.h.list.bounds.width - 1, y: f.point(of: w[4].lowerBound).y))
        #expect(f.drags.last?.end == lastOfFirstLine.upperBound, "\(f.drags)")
    }

    @Test("a right-to-left paragraph: dragging the end handle visually left — toward the line's end — grows the range in logical order")
    func rightToLeft() async throws {
        let text = String(repeating: "שלום עולם ומלואו כאן ", count: 12).trimmingCharacters(in: .whitespaces)
        let f = await Fixture(["Intro.", text], language: "he")
        defer { f.close() }
        let w = f.words
        try #require(f.line(of: w[0].lowerBound) == f.line(of: w[2].upperBound))
        // The line runs from the right: word 2 is left of word 0.
        try #require(f.point(of: w[2].lowerBound).x < f.point(of: w[0].lowerBound).x)
        f.select(w[0])
        let target = f.point(of: w[2].lowerBound + 1)
        try #require(target.x < (try f.centres().end).x)
        try f.drag(.end, to: target)
        #expect(f.drags.last.map { [$0.start, $0.end] } == [w[0].lowerBound, w[2].upperBound], "\(f.drags)")
        let ends = f.drags.map(\.end)
        #expect(ends == ends.sorted() && !ends.isEmpty, "\(ends)")
    }

    @Test("a handle drag holds the row queue as a finger on the list: a row above the top that grows while it runs waits, and the offset is not written; when it ends the row is re-configured")
    func listUnmovedDuringDrag() async throws {
        let filler = String(repeating: "The river ran slowly past the mill and the miller watched it. ", count: 6)
        let clock = ManualClock()
        let f = await Fixture(
            ["Intro.", filler, Self.alphabet, "Next one.", "And more."], paragraph: 2, translation: true, clock: clock)
        defer { f.close() }
        let c = f.c
        // Paragraph 1 on top with only its last ~120 pt on screen: UIKit moves a row less than half
        // visible by its whole growth, so growing it at rest makes the anchor write the offset.
        f.h.jump(ReadingPosition(chapter: 0, paragraph: 1, offset: 400))
        clock.advance(11)
        f.h.layout()
        try #require(c.collectionView.cellForItem(at: IndexPath(item: f.item, section: 0)) != nil)
        let top = c.content.index.itemIndexOf(chapter: 0, paragraph: 1)
        let topFrame = try #require(c.frame(of: top))
        try #require(f.h.list.contentOffset.y - topFrame.minY > topFrame.height / 2)
        f.owner = true
        f.select(f.words[2])
        let writes = c.place.offsetWrites
        try f.drag(.end, to: f.point(of: f.words[5].lowerBound + 1), end: nil)
        #expect(!f.drags.isEmpty)
        // Paragraph 1's translation grows it by many lines while the finger is on the handle.
        var grown = c.translation
        grown.translations[0]![1] = String(repeating: "A much longer translation of the paragraph on top. ", count: 20)
        f.h.show(grown)
        #expect(c.waitingRows.contains(top))
        // No write under the finger. (The offset's value is not asserted: re-configured at once, the
        // anchor puts the same value back, so only the write shows the difference.)
        #expect(c.place.offsetWrites == writes)
        c.handleDragged(.ended, at: .zero)
        f.h.layout()
        #expect(c.waitingRows.isEmpty)
        #expect(c.place.selectionGestures == 0)
        // Fixture facts: the row grew, and re-configured at rest the anchor wrote the offset.
        #expect(try #require(c.frame(of: top)).height > topFrame.height)
        #expect(c.place.offsetWrites > writes)
    }

    @Test("a reload while a long press holds the row queue (a new size) releases its hold first, so the re-jump's hold is kept; the press's later end releases nothing")
    func reloadReleasesHeldLongPress() async throws {
        let f = await Fixture(["Intro.", Self.alphabet])
        defer { f.close() }
        f.h.jump(ReadingPosition(chapter: 0, paragraph: 0, offset: 0))
        let word = f.point(of: f.words[3].lowerBound + 1)
        f.c.longPressed(.began, at: word)
        try #require(f.pressed == 1)
        #expect(f.c.place.selectionGestures == 1)
        f.h.resize(to: CGSize(width: 852, height: 393))
        #expect(f.c.place.selectionGestures == 0)
        #expect(!f.c.longPressHolds)
        #expect(f.c.isHolding, "the re-jump's hold ended at once")
        // A handle drag after the reload holds; the old press's late end does not release it.
        f.select(f.words[3])
        f.c.handleDragged(.began, at: try f.centres().end)
        try #require(f.c.place.selectionGestures == 1)
        f.c.longPressed(.ended, at: word)
        #expect(f.c.place.selectionGestures == 1)
        f.c.handleDragged(.ended, at: .zero)
        #expect(f.c.place.selectionGestures == 0)
    }

    @Test("a touch 30 pt from a handle's dot is not received, one 27 pt away is")
    func hitRadius() async throws {
        let f = await Fixture(["Intro.", Self.alphabet])
        defer { f.close() }
        f.select(f.words[13])  // "november"
        let centres = try f.centres()
        for (centre, away) in [(centres.start, CGFloat(-1)), (centres.end, 1)] {
            #expect(!f.c.handleReceives(at: CGPoint(x: centre.x + 30 * away, y: centre.y)))
            #expect(!f.c.handleReceives(at: CGPoint(x: centre.x, y: centre.y + 30)))
            #expect(f.c.handleReceives(at: CGPoint(x: centre.x + 27 * away, y: centre.y)))
            #expect(f.c.handleReceives(at: CGPoint(x: centre.x, y: centre.y + 27)))
        }
        // No selection: nothing is a handle.
        f.c.setSelection(nil)
        #expect(!f.c.handleReceives(at: centres.start))
    }

    @Test("the divider's grip still wins on its strip: a handle's dot within reach of the strip does not take a touch on it")
    func dividerWinsOnItsStrip() async throws {
        let f = await Fixture(["Intro.", Self.alphabet], translation: true)
        defer { f.close() }
        let divider = f.c.divider!
        // The word whose end lies nearest the rule.
        let oracle = Geometry.Oracle(f.cell.textBlock)
        let word = try #require(f.words.max { oracle.box($0.upperBound - 1).maxX < oracle.box($1.upperBound - 1).maxX })
        f.select(word)
        let end = try f.centres().end
        let strip = divider.convert(divider.strip.frame, to: f.h.list)
        let onStrip = CGPoint(x: strip.midX, y: end.y)
        try #require(hypot(onStrip.x - end.x, onStrip.y - end.y) < SelectionHandlesView.hitRadius)
        try #require(divider.receives(at: divider.convert(onStrip, from: f.h.list)))
        #expect(!f.c.handleReceives(at: onStrip))
        #expect(f.c.handleReceives(at: end))
    }

    @Test("release, cancel and failure after a begin each end the drag once and release the hold; states with no begin, and a begin off the handles, do nothing")
    func endsAlwaysOnce() async throws {
        let f = await Fixture(["Intro.", Self.alphabet])
        defer { f.close() }
        f.select(f.words[2])
        let centre = try f.centres().end
        for (n, state) in [UIGestureRecognizer.State.ended, .cancelled, .failed].enumerated() {
            f.c.handleDragged(.began, at: centre)
            #expect(f.c.place.selectionGestures == 1)
            f.c.handleDragged(.changed, at: CGPoint(x: centre.x + 40, y: centre.y))
            f.c.handleDragged(state, at: centre)
            #expect(f.ends == n + 1, "\(state)")
            #expect(f.c.place.selectionGestures == 0, "\(state)")
            #expect(f.c.handleDrag == nil, "\(state)")
            f.c.handleDragged(state, at: centre)  // a second end ends nothing
            #expect(f.ends == n + 1, "\(state)")
        }
        let reports = f.drags.count
        let away = try f.away()
        f.c.handleDragged(.began, at: away)
        #expect(f.c.place.selectionGestures == 0)
        f.c.handleDragged(.changed, at: CGPoint(x: away.x + 50, y: away.y))
        f.c.handleDragged(.cancelled, at: away)
        #expect(f.ends == 3)
        #expect(f.drags.count == reports)
    }

    @Test("a drag is tied to the selection it began on: another paragraph selected under it ends the drag once at the next move (the hold released, nothing reported for the new paragraph); its later moves and release do nothing")
    func dragTiedToItsSelection() async throws {
        let f = await Fixture(["Intro.", Self.alphabet, Self.alphabet])
        defer { f.close() }
        f.select(f.words[2])
        let centre = try f.centres().end
        f.c.handleDragged(.began, at: centre)
        try #require(f.c.handleDrag != nil)
        let other = ListSelection(chapter: 0, paragraph: 2, range: f.words[3])
        f.c.setSelection(other)
        let item = f.c.content.index.itemIndexOf(chapter: 0, paragraph: 2)
        try #require((f.c.collectionView.cellForItem(at: IndexPath(item: item, section: 0)) as? ParagraphCell)?.textBlock.highlight == other.range)
        f.c.handleDragged(.changed, at: CGPoint(x: centre.x + 60, y: centre.y))
        #expect(f.drags.isEmpty, "\(f.drags)")
        #expect(f.ends == 1)
        #expect(f.c.handleDrag == nil)
        #expect(f.c.place.selectionGestures == 0)
        f.c.handleDragged(.changed, at: CGPoint(x: centre.x + 90, y: centre.y))
        f.c.handleDragged(.ended, at: CGPoint(x: centre.x + 90, y: centre.y))
        #expect(f.drags.isEmpty && f.ends == 1, "\(f.drags) \(f.ends)")
    }

    @Test("an owner that ends the drag from its report ends it once: the move does not bring the drag back, and the release ends nothing more")
    func ownerEndsDragFromReport() async throws {
        let f = await Fixture(["Intro.", Self.alphabet])
        defer { f.close() }
        f.select(f.words[2])
        f.c.onSelectionDrag = { [unowned f] s, e in
            f.drags.append((s, e))
            f.c.cancelHandleDrag()
        }
        try f.drag(.end, to: f.point(of: f.words[4].lowerBound + 1), end: nil)
        #expect(f.drags.count == 1, "\(f.drags)")
        #expect(f.ends == 1)
        #expect(f.c.handleDrag == nil)
        #expect(f.c.place.selectionGestures == 0)
        f.c.handleDragged(.ended, at: .zero)
        #expect(f.ends == 1)
        #expect(f.c.place.selectionGestures == 0)
    }

    @Test("the selected paragraph without a cell on screen: a move reports nothing, and the drag still ends cleanly")
    func paragraphOffScreen() async throws {
        let more = (0..<30).map { "Paragraph \($0) of the rest, long enough to fill the screen several times over with words." }
        let f = await Fixture(["Intro.", Self.alphabet] + more)
        defer { f.close() }
        f.select(f.words[2])
        let centre = try f.centres().end
        f.c.handleDragged(.began, at: centre)
        f.h.list.contentOffset = CGPoint(x: 0, y: 2_000)  // the test scrolls; the list cannot under a drag
        f.h.layout()
        try #require(f.c.collectionView.cellForItem(at: IndexPath(item: f.item, section: 0)) == nil)
        f.c.handleDragged(.changed, at: CGPoint(x: centre.x + 60, y: centre.y + 2_000))
        #expect(f.drags.isEmpty)
        f.c.handleDragged(.ended, at: centre)
        #expect(f.ends == 1)
        #expect(f.c.place.selectionGestures == 0)
    }

    @Test("a reload during a handle drag (a new size) ends the drag as cancelled first, so the re-jump's hold is kept; the recognizer's later states end nothing")
    func reloadCancelsDrag() async throws {
        let f = await Fixture(["Intro.", Self.alphabet])
        defer { f.close() }
        f.h.jump(ReadingPosition(chapter: 0, paragraph: 0, offset: 0))
        f.select(f.words[2])
        let centre = try f.centres().end
        f.c.handleDragged(.began, at: centre)
        f.h.resize(to: CGSize(width: 852, height: 393))
        #expect(f.ends == 1)
        #expect(f.c.handleDrag == nil)
        #expect(f.c.place.selectionGestures == 0)
        #expect(f.c.isHolding, "the re-jump's hold ended at once")
        f.c.handleDragged(.changed, at: CGPoint(x: centre.x + 60, y: centre.y))
        f.c.handleDragged(.cancelled, at: centre)
        #expect(f.ends == 1)
        #expect(f.drags.isEmpty)
    }

    @Test("another book forgets the gestures held: a handle drag's late end releases nothing of a later long press's hold")
    func anotherBookForgetsGestures() async throws {
        let f = await Fixture(["Intro.", Self.alphabet])
        defer { f.close() }
        f.select(f.words[2])
        let centre = try f.centres().end
        f.c.longPressed(.began, at: f.point(of: f.words[5].lowerBound))
        f.c.handleDragged(.began, at: centre)
        #expect(f.c.place.selectionGestures == 2)
        let other = Book(
            title: "Other", author: "Tester",
            chapters: [Chapter(index: 0, title: "One", paragraphs: ["Intro.", Self.alphabet], images: [])],
            filePath: "other-book")
        let content = await Geometry.content(other)
        f.h.update(content: content, appearance: .defaults)
        #expect(f.c.handleDrag == nil)
        #expect(!f.c.longPressHolds)
        #expect(f.c.place.selectionGestures == 0)
        // A long press in the new book holds; the old drag's end does not release it.
        f.c.longPressed(.began, at: f.point(of: f.words[3].lowerBound))
        #expect(f.c.place.selectionGestures == 1)
        f.c.handleDragged(.ended, at: centre)
        #expect(f.c.place.selectionGestures == 1)
        #expect(f.ends == 0)
        f.c.longPressed(.ended, at: .zero)
        #expect(f.c.place.selectionGestures == 0)
    }

    // MARK: The recognizer

    @Test("the handles' drag is the list's: on the collection view, one touch, the controller its delegate; the list's pan waits for it (as for the grip) and nothing else does; it waits for nothing; no second tap recognizer; a touch reaching it begins it at once")
    func recognizerRelations() async throws {
        let f = await Fixture(["Intro.", Self.alphabet])
        defer { f.close() }
        let c = f.c
        let hr = c.handleRecognizer
        let list = f.h.list
        #expect(hr.view === list)
        #expect(hr is HandleDragRecognizer)
        #expect(hr.maximumNumberOfTouches == 1)
        #expect(hr.delegate === c)
        let ours = (list.gestureRecognizers ?? []).filter { $0.delegate === c }
        #expect(ours.count == 2 && ours.contains { $0 === hr } && ours.contains { $0 === c.longPressRecognizer })
        let taps = (list.gestureRecognizers ?? []).filter { $0 is UITapGestureRecognizer && $0.isEnabled }
        #expect(taps.count == 1 && taps.first === c.tapRecognizer)
        #expect(c.tapRecognizer.delegate == nil)
        let delegate: any UIGestureRecognizerDelegate = c
        #expect(delegate.gestureRecognizer?(hr, shouldBeRequiredToFailBy: list.panGestureRecognizer) == true)
        let grip = c.divider.dragRecognizer
        for other in [c.tapRecognizer, c.longPressRecognizer, grip] as [UIGestureRecognizer] {
            #expect(delegate.gestureRecognizer?(hr, shouldBeRequiredToFailBy: other) != true)
            #expect(delegate.gestureRecognizer?(hr, shouldRequireFailureOf: other) != true)
            #expect(delegate.gestureRecognizer?(hr, shouldRecognizeSimultaneouslyWith: other) != true)
        }
        #expect(delegate.gestureRecognizer?(list.panGestureRecognizer, shouldBeRequiredToFailBy: hr) != true)
        #expect(c.divider.gestureRecognizer(grip, shouldBeRequiredToFailBy: hr) == false)
        // A begun recognizer prevents the tap, the long press and the list's pan (UIKit's default;
        // whether they can be prevented is theirs, not ours to pin).
        for other in [c.tapRecognizer, c.longPressRecognizer, list.panGestureRecognizer] as [UIGestureRecognizer] {
            #expect(hr.canPrevent(other))
        }
        // Begins only on a handle.
        f.select(f.words[2])
        #expect(c.gestureRecognizerShouldBegin(PanAt(try f.centres().end, in: list)))
        #expect(!c.gestureRecognizerShouldBegin(PanAt(try f.away(), in: list)))
        // A touch that reaches it begins it at once, with no movement.
        let fresh = HandleDragRecognizer()
        let host = UIView()
        host.addGestureRecognizer(fresh)
        fresh.touchesBegan([UITouch()], with: UIEvent())
        #expect(fresh.state == .began)
    }

    /// The handles' recognizer as the controller sees it, at a location the test sets.
    final class PanAt: HandleDragRecognizer {
        let at: CGPoint
        weak var list: UIView?
        init(_ at: CGPoint, in list: UIView) {
            self.at = at
            self.list = list
            super.init(target: nil, action: nil)
        }

        override func location(in view: UIView?) -> CGPoint {
            guard let view, let list else { return at }
            return view.convert(at, from: list)
        }
    }

    // MARK: The caret geometry

    @Test("the caret nearest a point: before a character from its leading half, after it from its trailing half; the indent, the margin, above and below the text clamp to the nearest line's start or end (before its trailing space); a range's edge carets read back as its ends")
    func caretNearest() async throws {
        let f = await Fixture(["Intro.", Self.alphabet])
        defer { f.close() }
        let cell = f.cell
        let oracle = Geometry.Oracle(cell.textBlock)
        func caret(_ p: CGPoint) -> Int? { cell.originalCaret(nearest: Geometry.inCell(cell, p)) }
        for word in f.words.prefix(12) {
            for i in word {
                let box = oracle.box(i)
                #expect(caret(CGPoint(x: box.minX + box.width * 0.25, y: box.midY)) == i, "\(i) left")
                #expect(caret(CGPoint(x: box.minX + box.width * 0.75, y: box.midY)) == i + 1, "\(i) right")
            }
        }
        let lines = oracle.lines
        try #require(lines.count >= 3)
        let first = oracle.characters(lines[0].glyphs), second = oracle.characters(lines[1].glyphs)
        let length = (f.text as NSString).length
        #expect(caret(CGPoint(x: -20, y: lines[1].rect.midY)) == second.location)
        let secondEnd = NSMaxRange(second) - ((f.text as NSString).character(at: NSMaxRange(second) - 1) == 0x20 ? 1 : 0)
        #expect(caret(CGPoint(x: 5_000, y: lines[1].rect.midY)) == secondEnd)
        let firstEnd = NSMaxRange(first) - ((f.text as NSString).character(at: NSMaxRange(first) - 1) == 0x20 ? 1 : 0)
        try #require(firstEnd < NSMaxRange(first), "the first line ends in a space")
        #expect(caret(CGPoint(x: 5_000, y: lines[0].rect.minY - 200)) == firstEnd)
        #expect(caret(CGPoint(x: -20, y: lines[0].rect.minY - 200)) == first.location)
        #expect(caret(CGPoint(x: 5_000, y: lines.last!.rect.maxY + 200)) == length)
        for range in [f.words[2], f.words[13], 0..<length] {
            cell.setSelection(range, palette: .PAPER)
            let carets = try #require(cell.selectionCarets())
            #expect(cell.originalCaret(nearest: carets.start) == range.lowerBound, "\(range)")
            #expect(cell.originalCaret(nearest: carets.end) == range.upperBound, "\(range)")
        }
    }

    @Test("right to left: the leading half of a letter is its right half")
    func caretRightToLeft() async throws {
        let text = String(repeating: "שלום עולם ומלואו כאן ", count: 12).trimmingCharacters(in: .whitespaces)
        let f = await Fixture(["Intro.", text], language: "he")
        defer { f.close() }
        let cell = f.cell
        let oracle = Geometry.Oracle(cell.textBlock)
        for i in f.words[1] {
            let box = oracle.box(i)
            #expect(cell.originalCaret(nearest: Geometry.inCell(cell, CGPoint(x: box.minX + box.width * 0.75, y: box.midY))) == i, "\(i)")
            #expect(cell.originalCaret(nearest: Geometry.inCell(cell, CGPoint(x: box.minX + box.width * 0.25, y: box.midY))) == i + 1, "\(i)")
        }
    }

    // MARK: Timing

    @Test("timing (opt-in, TEST_RUNNER_MIRROLIT_TIMING=1): one drag step's geometry (the caret nearest the point) on a 50,000-character paragraph's line, phone and tablet, and a whole move with no range change",
          .enabled(if: ProcessInfo.processInfo.environment["MIRROLIT_TIMING"] == "1"),
          arguments: ["phone", "tablet"])
    func dragStepTiming(_ device: String) async throws {
        var text = ""
        while (text as NSString).length < 50_000 {
            text += "The river ran slowly past the mill, and the miller's daughter watched the water carry leaves. "
        }
        let f = await Fixture(["Intro.", text], size: device == "tablet" ? ReaderListHarness.tablet : ReaderListHarness.phone)
        defer { f.close() }
        f.select(f.words[2])
        f.h.layout()
        let cell = f.cell
        let oracle = Geometry.Oracle(cell.textBlock)
        let y = oracle.lines[1].rect.midY
        let glyphs = oracle.lines[1].glyphs.length
        let clock = ContinuousClock()
        var caret: [Double] = []
        for i in 0..<200 {
            let p = Geometry.inCell(cell, CGPoint(x: CGFloat(i % 100) * cell.bounds.width / 100, y: y))
            let start = clock.now
            _ = cell.originalCaret(nearest: p)
            caret.append(Geometry.milliseconds(clock.now - start))
        }
        let centre = try f.centres().end
        f.c.handleDragged(.began, at: centre)
        var move: [Double] = []
        for i in 0..<200 {
            let start = clock.now
            f.c.handleDragged(.changed, at: CGPoint(x: centre.x + CGFloat(i % 2) * 0.3, y: centre.y))
            move.append(Geometry.milliseconds(clock.now - start))
        }
        f.c.handleDragged(.ended, at: centre)
        func median(_ v: [Double]) -> Double { v.sorted()[v.count / 2] }
        print("TIMING drag step \(device): \(glyphs) glyphs on the line; caret median \(median(caret)) ms, max \(caret.max()!) ms; whole move median \(median(move)) ms")
    }
}

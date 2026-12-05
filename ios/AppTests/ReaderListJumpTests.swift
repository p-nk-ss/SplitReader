import MirrolitCore
import Testing
import UIKit
@testable import Mirrolit

/// Positions compared as the place tests compare them: chapter and paragraph exact, offset ± 1.
func samePlace(_ a: ReadingPosition, _ b: ReadingPosition) -> Bool {
    a.chapter == b.chapter && a.paragraph == b.paragraph && abs(a.offset - b.offset) <= 1
}

/// The paragraph actually at the top of the list, read from the row frames (not through the
/// controller's own position code): the first row whose bottom is below the top edge.
@MainActor
func topOnScreen(_ h: ReaderListHarness) -> ReadingPosition {
    let top = h.list.contentOffset.y
    let rows = h.controller.content.index.rows
    for row in h.controller.visibleRows {
        guard let frame = h.controller.frame(of: row), frame.maxY > top else { continue }
        if case let .paragraph(c, p) = rows[row] {
            return ReadingPosition(chapter: c, paragraph: p, offset: Int((top - frame.minY).rounded()))
        }
        // A masthead, picture or the end padding: the next paragraph row, offset 0.
        for next in (row + 1)..<rows.count {
            if case let .paragraph(c, p) = rows[next] { return ReadingPosition(chapter: c, paragraph: p) }
        }
    }
    return .START
}

/// The reader list's place: one jump path, its hold, and the place kept across every reload.
@MainActor
struct ReaderListJumpTests {
    private let files: ReaderTestFiles
    private let book: Book

    init() throws {
        files = try ReaderTestFiles()
        book = generatedBook(files: files)
    }

    private func content(_ book: Book? = nil, showIllustrations: Bool = true) async -> ReaderContent {
        await ReaderContent.make(book: book ?? self.book, showIllustrations: showIllustrations, sizes: PictureSizes())
    }

    private func row(_ h: ReaderListHarness, _ c: Int, _ p: Int) -> Int {
        h.controller.content.index.itemIndexOf(chapter: c, paragraph: p)
    }

    private static func appearance(_ change: (inout ReadingAppearance) -> Void = { _ in }) -> ReadingAppearance {
        var a = ReadingAppearance.defaults
        change(&a)
        return a
    }

    /// Ends the hold as a finger landing on the list would, without moving it.
    private func endHold(_ h: ReaderListHarness) {
        h.controller.scrollViewWillBeginDragging(h.list)
        h.layout()
    }

    // MARK: Jump

    @Test("a far jump lands on its paragraph and offset (25:60:37 → 25:60:37)")
    func farJump() async {
        let h = ReaderListHarness(content: await content())
        defer { h.close(); files.close() }
        h.jump(ReadingPosition(chapter: 25, paragraph: 60, offset: 37))
        #expect(abs(h.screenTop(of: row(h, 25, 60))! + 37) <= 1)
        #expect(h.controller.isHolding)
        endHold(h)
        #expect(samePlace(topOnScreen(h), ReadingPosition(chapter: 25, paragraph: 60, offset: 37)), "\(topOnScreen(h))")
        #expect(samePlace(h.controller.currentPosition(), ReadingPosition(chapter: 25, paragraph: 60, offset: 37)))
    }

    @Test("a jump to the last paragraph of the book clamps at the end and currentPosition names the top paragraph there")
    func lastParagraph() async {
        let h = ReaderListHarness(content: await content())
        defer { h.close(); files.close() }
        let last = ReadingPosition(chapter: 39, paragraph: 124)
        h.jump(last)
        #expect(abs(h.list.contentOffset.y - h.maxOffset) <= 0.5)
        // The target cannot reach the top: once the list has settled at the end, the paragraph on
        // top is reported while the hold still runs (R12), and after it.
        #expect(h.controller.isHolding)
        let top = topOnScreen(h)
        #expect(top.chapter == 39 && top.paragraph < 124)
        #expect(h.controller.currentPosition() == top)
        endHold(h)
        #expect(h.controller.currentPosition() == top)
    }

    @Test("a chapter jump shows the masthead on top and reports (c, 0, 0)")
    func chapterJump() async {
        let clock = ManualClock()
        let h = ReaderListHarness(content: await content(), clock: clock)
        defer { h.close(); files.close() }
        h.jump(ReadingPosition(chapter: 12, paragraph: 40, offset: 99), atChapterStart: true)
        let masthead = h.controller.content.index.chapterStartItem(12)
        #expect(abs(h.screenTop(of: masthead)!) <= 0.5)
        clock.advance(1)
        #expect(h.positions == [ReadingPosition(chapter: 12, paragraph: 0)])
        endHold(h)
        #expect(h.controller.currentPosition() == ReadingPosition(chapter: 12, paragraph: 0))
    }

    @Test("an offset beyond the paragraph's height lands inside that paragraph")
    func offsetBeyond() async {
        let h = ReaderListHarness(content: await content())
        defer { h.close(); files.close() }
        h.jump(ReadingPosition(chapter: 25, paragraph: 60, offset: 5_000))
        let frame = h.controller.frame(of: row(h, 25, 60))!
        #expect(abs(h.screenTop(of: row(h, 25, 60))! + frame.height - 1) <= 1)
        endHold(h)
        let top = h.controller.currentPosition()
        #expect(top.chapter == 25 && top.paragraph == 60 && top.offset > 0 && top.offset < Int(frame.height))
    }

    @Test("a jump to a position not in the book (chapter 99) goes to the nearest one")
    func notInBook() async {
        let clock = ManualClock()
        let h = ReaderListHarness(content: await content(), clock: clock)
        defer { h.close(); files.close() }
        h.jump(ReadingPosition(chapter: 99, paragraph: 0))
        #expect(abs(h.screenTop(of: h.controller.content.index.chapterStartItem(39))!) <= 0.5)
        endHold(h)
        #expect(h.controller.currentPosition() == ReadingPosition(chapter: 39, paragraph: 0))
        // A paragraph the chapter lacks: its masthead, shown from its top (the offset was the
        // paragraph's, not the masthead's).
        h.jump(ReadingPosition(chapter: 25, paragraph: 9_999, offset: 500))
        let masthead = h.controller.content.index.chapterStartItem(25)
        #expect(abs(h.screenTop(of: masthead)!) <= 0.5)
        endHold(h)
        #expect(h.controller.currentPosition() == ReadingPosition(chapter: 25, paragraph: 0))
    }

    /// One-sentence paragraphs: rows far under the 160 pt estimate.
    private static let shortBook = makeBook((0..<40).map { c in
        (title: "C\(c)", paragraphs: (0..<125).map { "\(c):\($0) The river ran past the mill." }, images: [ChapterImage]())
    })

    /// Window, one-sentence rows, prefetching (off: a row is more often first measured as it
    /// straddles the top edge, as in a fast fling).
    nonisolated private static let scrollUpCases: [(String, Bool, Bool)] = [
        ("phone", false, true), ("tablet", false, true), ("phone", true, true),
        ("phone", false, false), ("tablet", false, false), ("phone", true, false),
    ]

    @Test("after a far jump, scrolling up 3,000 pt in drag-sized 20 pt steps never moves the text by more than the step ± 1 pt",
          arguments: scrollUpCases)
    func scrollUpAfterFarJump(window: String, shortRows: Bool, prefetch: Bool) async {
        let size = window == "tablet" ? ReaderListHarness.tablet : ReaderListHarness.phone
        let h = ReaderListHarness(content: await content(shortRows ? Self.shortBook : nil), size: size)
        defer { h.close(); files.close() }
        h.list.isPrefetchingEnabled = prefetch
        h.jump(ReadingPosition(chapter: 25, paragraph: 60, offset: 37))
        endHold(h)
        var worst: CGFloat = 0
        for step in 0..<150 {
            // The paragraph on top before the step (a row entering above it comes in through the top edge).
            let top = h.list.contentOffset.y
            let anchor = h.controller.visibleRows.first { h.controller.frame(of: $0)!.maxY > top }!
            let before = h.screenTop(of: anchor)!
            h.drag(by: -20)
            let after = h.screenTop(of: anchor)!
            worst = max(worst, abs(after - before - 20))
            #expect(abs(after - before - 20) <= 1,
                    "\(window) short \(shortRows) prefetch \(prefetch) step \(step): row \(anchor) moved \(after - before)")
            if h.list.contentOffset.y <= 0 { break }
        }
        print("ReaderListJumpTests.scrollUpAfterFarJump \(window) short \(shortRows) prefetch \(prefetch): worst drift \(worst) pt")
    }

    /// A row's self-sizing as UIKit reports it to the layout: `original` at `minY`, 160 pt tall
    /// (the estimate), measured at 42 pt. Returns the adjustment on the context it invalidates with.
    private func measure(
        _ layout: ReaderListLayout, item: Int, minY: CGFloat, width: CGFloat, uikitAdjustment: CGFloat = 0
    ) -> CGFloat {
        let original = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: item, section: 0))
        original.frame = CGRect(x: 0, y: minY, width: width, height: ReaderListController.estimatedRowHeight)
        let preferred = original.copy() as! UICollectionViewLayoutAttributes
        preferred.frame.size.height = 42
        guard layout.shouldInvalidateLayout(forPreferredLayoutAttributes: preferred, withOriginalAttributes: original)
        else { return .nan }
        let context = layout.invalidationContext(forPreferredLayoutAttributes: preferred, withOriginalAttributes: original)
        context.contentOffsetAdjustment.y = uikitAdjustment
        layout.invalidateLayout(with: context)
        return context.contentOffsetAdjustment.y
    }

    @Test("a row measured above or across the top edge moves the offset by its change of height, unless UIKit did or a hold runs; one below does not")
    func layoutCompensation() async {
        let h = ReaderListHarness(content: await content(Self.shortBook))
        defer { h.close(); files.close() }
        h.jump(ReadingPosition(chapter: 25, paragraph: 60))
        let layout = h.list.collectionViewLayout as! ReaderListLayout
        let width = h.list.bounds.width
        let top = h.list.contentOffset.y
        let item = h.controller.visibleRows.min()! - 3
        // While the jump's hold runs: nothing.
        #expect(h.controller.isHolding)
        #expect(measure(layout, item: item, minY: top - 100, width: width) == 0)
        endHold(h)
        let free = h.list.contentOffset.y
        // Straddling the top edge, and wholly above it: the change of height (160 → 42).
        #expect(measure(layout, item: item, minY: free - 100, width: width) == -118)
        h.layout()
        #expect(measure(layout, item: item, minY: h.list.contentOffset.y - 300, width: width) == -118)
        h.layout()
        // UIKit's own adjustment is kept, not added to.
        #expect(measure(layout, item: item, minY: h.list.contentOffset.y - 300, width: width, uikitAdjustment: -50) == -50)
        h.layout()
        // Below the top edge: nothing.
        #expect(measure(layout, item: item + 10, minY: h.list.contentOffset.y + 10, width: width) == 0)
        h.layout()
        // Never past the content's top.
        h.list.contentOffset.y = 30
        h.layout()
        #expect(measure(layout, item: 1, minY: 0, width: width) == -30)
    }

    /// Only the first half of `measure`: UIKit asks whether a row above the top edge invalidates.
    private func note(_ layout: ReaderListLayout, item: Int, minY: CGFloat, width: CGFloat) {
        let original = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: item, section: 0))
        original.frame = CGRect(x: 0, y: minY, width: width, height: ReaderListController.estimatedRowHeight)
        let preferred = original.copy() as! UICollectionViewLayoutAttributes
        preferred.frame.size.height = 42
        #expect(layout.shouldInvalidateLayout(forPreferredLayoutAttributes: preferred, withOriginalAttributes: original))
    }

    /// An invalidation with no row of its own; returns the adjustment it carries.
    private func unrelatedInvalidation(_ layout: ReaderListLayout) -> CGFloat {
        let kind = ReaderListLayout.invalidationContextClass as! UICollectionViewLayoutInvalidationContext.Type
        let context = kind.init()
        layout.invalidateLayout(with: context)
        return context.contentOffsetAdjustment.y
    }

    @Test("a noted change of height is dropped when compensation is off by the time it is consumed, and never accumulates")
    func pendingCompensationIsNotKept() async {
        let h = ReaderListHarness(content: await content(Self.shortBook))
        defer { h.close(); files.close() }
        h.jump(ReadingPosition(chapter: 25, paragraph: 60))
        endHold(h)
        let layout = h.list.collectionViewLayout as! ReaderListLayout
        let width = h.list.bounds.width
        let item = h.controller.visibleRows.min()! - 3
        let owner = layout.compensates
        defer { layout.compensates = owner }
        var on = true
        layout.compensates = { on }

        // Noted while free, consumed after a jump began: nothing, and nothing left for later.
        note(layout, item: item, minY: h.list.contentOffset.y - 300, width: width)
        on = false
        #expect(unrelatedInvalidation(layout) == 0)
        on = true
        #expect(unrelatedInvalidation(layout) == 0)

        // Two passes noted, one consumed: one row's change, not the sum.
        note(layout, item: item, minY: h.list.contentOffset.y - 300, width: width)
        note(layout, item: item, minY: h.list.contentOffset.y - 300, width: width)
        #expect(unrelatedInvalidation(layout) == -118)
        #expect(unrelatedInvalidation(layout) == 0)
    }

    @Test("changes of different rows above the top edge noted before one invalidation add up; a note left after a layout pass is dropped")
    func notedChangesAddUp() async {
        let h = ReaderListHarness(content: await content(Self.shortBook))
        defer { h.close(); files.close() }
        h.jump(ReadingPosition(chapter: 25, paragraph: 60))
        endHold(h)
        let layout = h.list.collectionViewLayout as! ReaderListLayout
        let width = h.list.bounds.width
        let item = h.controller.visibleRows.min()! - 3
        let top = h.list.contentOffset.y
        // Noted, then a layout pass of the collection view with no invalidation in it (no row changed):
        // the note is dropped at the pass's end, not added to a later invalidation.
        note(layout, item: item, minY: top - 400, width: width)
        h.list.setNeedsLayout()
        h.layout()
        #expect(unrelatedInvalidation(layout) == 0)
        // Two rows sized before one invalidation: 2 × (160 → 42).
        note(layout, item: item, minY: top - 400, width: width)
        note(layout, item: item - 1, minY: top - 560, width: width)
        #expect(unrelatedInvalidation(layout) == -236)
        #expect(unrelatedInvalidation(layout) == 0)
    }

    @Test("the layout adjusts nothing while a jump places the list or its hold runs")
    func noCompensationDuringHold() async {
        let h = ReaderListHarness(content: await content(Self.shortBook))
        defer { h.close(); files.close() }
        h.list.isPrefetchingEnabled = false
        let layout = h.list.collectionViewLayout as! ReaderListLayout
        let compensations = layout.compensations
        h.controller.place.jumpPasses = 1  // the rest of the settling happens under the hold
        h.controller.jump(ReaderJump(position: ReadingPosition(chapter: 30, paragraph: 70, offset: 20)))
        h.layout()
        #expect(h.controller.isHolding)
        #expect(layout.compensations == compensations)
        #expect(abs(h.screenTop(of: row(h, 30, 70))! + 20) <= 1)
    }

    // MARK: Hold

    @Test("rows below settling after a jump do not move the target; a jump into badly estimated rows ends its layout")
    func rowsSettle() async {
        // Paragraphs of ~1,500 characters: several times the 160 pt estimate.
        let long = (0..<6).map { c in
            (title: "C\(c)", paragraphs: (0..<40).map { p in
                "\(c):\(p) " + String(repeating: "The miller's daughter watched the water carry leaves toward the sea. ", count: 22)
            }, images: [ChapterImage]())
        }
        let h = ReaderListHarness(content: await content(makeBook(long)))
        defer { h.close(); files.close() }
        h.controller.place.jumpPasses = 1  // one synchronous pass: the rest is the hold's
        h.controller.jump(ReaderJump(position: ReadingPosition(chapter: 5, paragraph: 37, offset: 37)))
        #expect(h.layout(), "layout still pending after 50 rounds")
        #expect(h.controller.isHolding)
        #expect(abs(h.screenTop(of: row(h, 5, 37))! + 37) <= 1)
        // A target offset longer than the 160 pt estimate is reported whole once the row is measured.
        h.controller.jump(ReaderJump(position: ReadingPosition(chapter: 2, paragraph: 11, offset: 500)))
        h.layout()
        #expect(h.controller.currentPosition() == ReadingPosition(chapter: 2, paragraph: 11, offset: 500))
        h.controller.jump(ReaderJump(position: ReadingPosition(chapter: 5, paragraph: 37, offset: 37)))
        h.layout()
        endHold(h)
        #expect(samePlace(topOnScreen(h), ReadingPosition(chapter: 5, paragraph: 37, offset: 37)), "\(topOnScreen(h))")
    }

    @Test("a drag ends the hold; UIKit moving the offset inside its layout pass does not")
    func dragEndsHold() async {
        let h = ReaderListHarness(content: await content())
        defer { h.close(); files.close() }
        h.jump(ReadingPosition(chapter: 25, paragraph: 60, offset: 37))
        let held = h.list.contentOffset.y
        h.moveInsideLayoutPass(by: 80)  // UIKit moving the offset itself: the hold puts it back
        #expect(h.controller.isHolding)
        #expect(abs(h.list.contentOffset.y - held) <= 0.25)
        h.drag(by: 100)
        #expect(!h.controller.isHolding)
        #expect(abs(h.list.contentOffset.y - (held + 100)) <= 0.25)
    }

    @Test("the hold ends after 10 s")
    func holdDeadline() async {
        let clock = ManualClock()
        let h = ReaderListHarness(content: await content(), clock: clock)
        defer { h.close(); files.close() }
        h.jump(ReadingPosition(chapter: 25, paragraph: 60, offset: 37))
        clock.advance(9.9)
        #expect(h.controller.isHolding)
        clock.advance(0.2)
        #expect(!h.controller.isHolding)
        let at = h.list.contentOffset.y
        h.list.contentOffset.y += 80
        h.layout()
        #expect(abs(h.list.contentOffset.y - (at + 80)) <= 0.25)
    }

    @Test("a second jump replaces the first")
    func secondJump() async {
        let clock = ManualClock()
        let h = ReaderListHarness(content: await content(), clock: clock)
        defer { h.close(); files.close() }
        h.jump(ReadingPosition(chapter: 25, paragraph: 60, offset: 37))
        clock.advance(5)
        h.jump(ReadingPosition(chapter: 10, paragraph: 5, offset: 12))
        clock.advance(6)  // past the first jump's deadline
        #expect(h.controller.isHolding)
        h.layout()
        #expect(abs(h.screenTop(of: row(h, 10, 5))! + 12) <= 1)
        clock.advance(5)
        #expect(!h.controller.isHolding)
        #expect(samePlace(h.controller.currentPosition(), ReadingPosition(chapter: 10, paragraph: 5, offset: 12)))
    }

    // MARK: Place kept

    /// Opens the generated book at its start and reads on by drags of 700 pt for 12 screens (so the
    /// rows above the place have their real heights, not the estimate), then 20 pt more (no hold
    /// running), with that place reported.
    private func reading(
        _ clock: ManualClock, appearance: ReadingAppearance = .defaults, size: CGSize = ReaderListHarness.phone
    ) async -> (ReaderListHarness, ReadingPosition) {
        let h = ReaderListHarness(content: await content(), appearance: appearance, size: size, clock: clock)
        h.controller.startAtTop()
        for _ in 0..<12 { h.drag(by: 700) }
        h.drag(by: 20)
        clock.advance(1)
        let place = h.controller.currentPosition()
        return (h, place)
    }

    /// After a change: the same paragraph is on top, at the same offset (± 1) or, when the paragraph
    /// is now shorter than that, at its last point; nothing else was reported. Returns the place.
    @discardableResult
    private func expectKept(
        _ h: ReaderListHarness, _ clock: ManualClock, _ place: ReadingPosition, _ what: String
    ) -> ReadingPosition {
        let reports = h.positions.count
        clock.advance(1)
        var kept = place
        let height = Int(h.controller.frame(of: row(h, place.chapter, place.paragraph))!.height)
        kept.offset = min(place.offset, height - 1)
        #expect(h.positions.count == reports || (h.positions.count == reports + 1 && h.positions.last == kept),
                "\(what): reported \(h.positions[reports...])")
        #expect(h.controller.isHolding, "\(what): no fresh hold")  // rule 3: the change re-jumped
        endHold(h)
        #expect(samePlace(topOnScreen(h), kept), "\(what): \(topOnScreen(h)) instead of \(kept)")
        #expect(samePlace(h.controller.currentPosition(), kept), "\(what)")
        return kept
    }

    @Test("text size 14 → 30 keeps the top paragraph")
    func textSize() async {
        let clock = ManualClock()
        let (h, place) = await reading(clock, appearance: Self.appearance { $0.textSize = 14 })
        defer { h.close(); files.close() }
        h.update(appearance: Self.appearance { $0.textSize = 30 })
        expectKept(h, clock, place, "text size")
    }

    @Test("margins 4 → 48")
    func margins() async {
        let clock = ManualClock()
        let (h, place) = await reading(clock, appearance: Self.appearance { $0.horizontalMargin = 4 })
        defer { h.close(); files.close() }
        h.update(appearance: Self.appearance { $0.horizontalMargin = 48 })
        expectKept(h, clock, place, "margins")
    }

    @Test("justify and hyphenation toggled")
    func justifyHyphenation() async {
        let clock = ManualClock()
        let (h, place) = await reading(clock, appearance: Self.appearance { $0.justify = true; $0.hyphenate = true })
        defer { h.close(); files.close() }
        h.update(appearance: Self.appearance { $0.justify = false; $0.hyphenate = true })
        expectKept(h, clock, place, "justify off")
        h.update(appearance: Self.appearance { $0.justify = false; $0.hyphenate = false })
        expectKept(h, clock, place, "hyphenation off")
    }

    @Test("illustrations off then on, the top row being a picture")
    func illustrations() async {
        let clock = ManualClock()
        let h = ReaderListHarness(content: await content(), clock: clock)
        defer { h.close(); files.close() }
        let rows = h.controller.content.index.rows
        // A picture deep in the book with a paragraph right after it.
        let picture = rows.indices.first { i in
            i > rows.count / 2 && { if case .image = rows[i] { true } else { false } }()
                && { if case .paragraph = rows[i + 1] { true } else { false } }()
        }!
        guard case let .paragraph(c, p) = rows[picture + 1] else { return }
        h.jump(ReadingPosition(chapter: c, paragraph: p))
        h.drag(by: -10)  // the picture's last 10 pt on top
        #expect(h.controller.visibleRows.first { h.controller.frame(of: $0)!.maxY > h.list.contentOffset.y } == picture)
        clock.advance(1)
        let place = ReadingPosition(chapter: c, paragraph: p)
        #expect(h.controller.currentPosition() == place)
        h.update(content: h.controller.content.with(showIllustrations: false), appearance: .defaults)
        expectKept(h, clock, place, "illustrations off")
        h.update(content: h.controller.content.with(showIllustrations: true), appearance: .defaults)
        expectKept(h, clock, place, "illustrations on")
    }

    @Test("rotating 393×852 → 852×393 and back keeps the top paragraph")
    func rotation() async {
        let clock = ManualClock()
        let (h, place) = await reading(clock)
        defer { h.close(); files.close() }
        h.resize(to: CGSize(width: 852, height: 393))
        let landscape = expectKept(h, clock, place, "landscape")
        h.resize(to: ReaderListHarness.phone)
        expectKept(h, clock, landscape, "portrait")
    }

    @Test("iPad 1210 → 600 pt width keeps it")
    func splitView() async {
        let clock = ManualClock()
        let (h, place) = await reading(clock, size: ReaderListHarness.tablet)
        defer { h.close(); files.close() }
        h.resize(to: CGSize(width: 600, height: ReaderListHarness.tablet.height))
        expectKept(h, clock, place, "600 pt")
    }

    /// The masthead of `chapter` is the row on top, its top at the list's top edge (± 0.5 pt).
    private func mastheadOnTop(_ h: ReaderListHarness, _ chapter: Int) -> Bool {
        guard let top = h.screenTop(of: h.controller.content.index.chapterStartItem(chapter)) else { return false }
        return abs(top) <= 0.5
    }

    nonisolated private static let windows = ["phone", "tablet"]

    @Test("a never-read book keeps its first masthead on top across text size 14 → 30 and a rotation", arguments: windows)
    func mastheadKeptAtStart(window: String) async {
        let clock = ManualClock()
        let size = window == "tablet" ? ReaderListHarness.tablet : ReaderListHarness.phone
        let h = ReaderListHarness(
            content: await content(), appearance: Self.appearance { $0.textSize = 14 }, size: size, clock: clock)
        defer { h.close(); files.close() }
        h.controller.startAtTop()
        h.layout()
        clock.advance(1)
        #expect(mastheadOnTop(h, 0), "\(window): at open")

        h.update(appearance: Self.appearance { $0.textSize = 30 })
        endHold(h)
        #expect(mastheadOnTop(h, 0), "\(window) text size: masthead at \(String(describing: h.screenTop(of: 0)))")

        h.resize(to: CGSize(width: size.height, height: size.width))
        endHold(h)
        #expect(mastheadOnTop(h, 0), "\(window) rotation: masthead at \(String(describing: h.screenTop(of: 0)))")
    }

    @Test("stopped on chapter 2's masthead mid-book, the masthead stays on top across text size 14 → 30 and a rotation; partly scrolled past, it comes back whole",
          arguments: windows)
    func mastheadKeptMidBook(window: String) async {
        let clock = ManualClock()
        let size = window == "tablet" ? ReaderListHarness.tablet : ReaderListHarness.phone
        let h = ReaderListHarness(
            content: await content(), appearance: Self.appearance { $0.textSize = 14 }, size: size, clock: clock)
        defer { h.close(); files.close() }
        h.jump(ReadingPosition(chapter: 2, paragraph: 0), atChapterStart: true)
        endHold(h)  // the reader stopped there: no hold runs when the change comes
        clock.advance(1)
        #expect(mastheadOnTop(h, 2))

        h.update(appearance: Self.appearance { $0.textSize = 30 })
        endHold(h)
        let masthead = h.controller.content.index.chapterStartItem(2)
        #expect(mastheadOnTop(h, 2), "\(window) text size: masthead at \(String(describing: h.screenTop(of: masthead)))")

        h.resize(to: CGSize(width: size.height, height: size.width))
        endHold(h)
        #expect(mastheadOnTop(h, 2), "\(window) rotation: masthead at \(String(describing: h.screenTop(of: masthead)))")

        // 10 pt of the masthead scrolled past the top: a change shows it from its top again.
        h.drag(by: 10)
        clock.advance(1)
        #expect(abs(h.screenTop(of: masthead)! + 10) <= 0.5)
        h.update(appearance: Self.appearance { $0.textSize = 14 })
        endHold(h)
        #expect(mastheadOnTop(h, 2), "\(window) partly past: masthead at \(String(describing: h.screenTop(of: masthead)))")
    }

    @Test("a theme change does not jump and reports nothing")
    func theme() async {
        let clock = ManualClock()
        let (h, _) = await reading(clock)
        defer { h.close(); files.close() }
        let reports = h.positions.count
        let offset = h.list.contentOffset.y
        let measured = h.controller.heights.measuredCounts
        h.update(appearance: Self.appearance { $0.theme = .NIGHT })
        clock.advance(1)
        #expect(!h.controller.isHolding)
        #expect(h.list.contentOffset.y == offset)
        #expect(h.positions.count == reports)
        // Ruling R4: a theme change re-measures nothing. Every height measured before is still the one
        // measurement of its key, and no key is measured twice; rows UIKit sizes for the first time
        // (it may at any time) are allowed.
        let after = h.controller.heights.measuredCounts
        let remeasured = measured.filter { after[$0.key] != $0.value }
        #expect(remeasured.isEmpty, "re-measured: \(remeasured.keys)")
        #expect(h.controller.heights.mostMeasurementsOfOneKey == 1, "\(h.controller.heights.mostMeasurementsOfOneKey)")
        for case let cell as ParagraphCell in h.list.visibleCells {
            #expect(cell.textBlock.attributedText.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor
                == ReaderPalette.of(.NIGHT).ink)
        }
    }

    @Test("in a 50,000-character paragraph, position (0, 0, 9000) survives a rotation as paragraph 0 with an offset greater than 0")
    func longParagraph() async {
        let text = String(String(repeating: "Mississippi steamboats outmanoeuvred extraordinarily ", count: 1_000).prefix(50_000))
        let clock = ManualClock()
        let h = ReaderListHarness(content: await content(makeBook([("Long", [text], [])])), clock: clock)
        defer { h.close(); files.close() }
        h.jump(ReadingPosition(chapter: 0, paragraph: 0, offset: 9_000))
        #expect(abs(h.screenTop(of: 1)! + 9_000) <= 1)
        let portraitHeight = h.controller.frame(of: 1)!.height
        endHold(h)  // the hold after the rotation is the rotation's own
        h.resize(to: CGSize(width: 852, height: 393))
        #expect(h.controller.isHolding)
        endHold(h)
        let top = topOnScreen(h)
        #expect(top.chapter == 0 && top.paragraph == 0 && top.offset > 0, "\(top)")
        #expect(abs(top.offset - 9_000) <= 1)

        // Back in portrait, deep in the paragraph: an offset past its landscape height.
        h.resize(to: ReaderListHarness.phone)
        let deep = Int(portraitHeight) - 200
        h.jump(ReadingPosition(chapter: 0, paragraph: 0, offset: deep))
        endHold(h)
        h.resize(to: CGSize(width: 852, height: 393))
        let landscape = h.controller.frame(of: 1)!
        #expect(CGFloat(deep) > landscape.height)
        #expect(h.controller.isHolding)
        // The hold aims at the paragraph's last point; the list stops at the scroll end, and that is
        // the place reported while the hold runs (R12) and after it.
        #expect(h.controller.heldOffset == Int(landscape.height) - 1)
        #expect(abs(h.list.contentOffset.y - h.maxOffset) <= 0.5)
        let end = topOnScreen(h)
        #expect(end.chapter == 0 && end.paragraph == 0 && end.offset == Int((h.maxOffset - landscape.minY).rounded()), "\(end)")
        #expect(h.controller.currentPosition() == end)
        endHold(h)
        #expect(topOnScreen(h) == end)
    }

    @Test("a jump that arrives while a finger is on the list moves it once and does not hold; a finger moving the list ends a hold")
    func jumpMidDrag() async {
        let h = ReaderListHarness(content: await content())
        defer { h.close(); files.close() }
        h.controller.place.trackingOverride = true
        h.jump(ReadingPosition(chapter: 25, paragraph: 60, offset: 37))
        #expect(abs(h.screenTop(of: row(h, 25, 60))! + 37) <= 1)
        #expect(!h.controller.isHolding)
        h.controller.place.trackingOverride = false
        h.jump(ReadingPosition(chapter: 10, paragraph: 5))
        #expect(h.controller.isHolding)
        h.controller.place.trackingOverride = true  // a touch that began after the jump moves the list
        h.list.contentOffset.y += 40
        h.layout()
        #expect(!h.controller.isHolding)
        #expect(abs(h.screenTop(of: row(h, 10, 5))! + 40) <= 1)
    }

    @Test("a correction stopped by the per-turn cap is made on the next turn")
    func capRetry() async {
        let h = ReaderListHarness(content: await content())
        defer { h.close(); files.close() }
        h.jump(ReadingPosition(chapter: 25, paragraph: 60, offset: 37))
        let held = h.list.contentOffset.y
        h.controller.place.corrections = ReaderListController.correctionsPerTurn
        h.controller.place.correctionsReset = true  // as if this turn's reset were already pending
        h.moveInsideLayoutPass(by: 80)
        #expect(h.controller.isHolding)
        #expect(abs(h.list.contentOffset.y - held) <= 0.25)
    }

    // MARK: A scroll the app did not make; rows that change height under a hold

    @Test("a scroll the app did not make (outside a layout pass, no finger) ends the hold; its place is kept and reported")
    func foreignScrollEndsHold() async {
        let clock = ManualClock()
        let h = ReaderListHarness(content: await content(), clock: clock)
        defer { h.close(); files.close() }
        h.jump(ReadingPosition(chapter: 25, paragraph: 60, offset: 37))
        clock.advance(1)
        #expect(h.controller.isHolding)
        let held = h.list.contentOffset.y
        h.list.contentOffset.y += 80  // VoiceOver, the keyboard, a pointer wheel
        h.layout()
        #expect(!h.controller.isHolding)
        #expect(abs(h.list.contentOffset.y - (held + 80)) <= 0.25)
        clock.advance(1)
        let place = topOnScreen(h)
        #expect(samePlace(h.controller.currentPosition(), place))
        #expect(h.positions.last.map { samePlace($0, place) } == true, "reported \(h.positions)")
        #expect(!samePlace(place, ReadingPosition(chapter: 25, paragraph: 60, offset: 37)))
        // It stays there: no later pass puts the old target back.
        clock.advance(11)
        h.layout()
        #expect(abs(h.list.contentOffset.y - (held + 80)) <= 0.25)
    }

    @Test("during a hold, the target row across the top edge and a row above it change height: the hold wins, the target stays on top, the hold runs on",
          arguments: ["phone", "tablet"], ["20 pt in", "10 pt left"])
    func holdWinsOverHeightChanges(window: String, into: String) async {
        let clock = ManualClock()
        let book = makeBook((0..<10).map { c in (title: "C\(c)", paragraphs: prose(60, chapter: c), images: [ChapterImage]()) })
        let h = ReaderListHarness(
            content: await content(book, showIllustrations: false),
            size: window == "tablet" ? ReaderListHarness.tablet : ReaderListHarness.phone, clock: clock,
            rowHeight: { 60 + CGFloat(($0 * 37) % 120) })
        defer { h.close(); files.close() }
        let item = row(h, 5, 30)
        let offset = into == "20 pt in" ? 20 : Int(h.storedHeight(ofRow: item)) - 10
        let target = ReadingPosition(chapter: 5, paragraph: 30, offset: offset)
        h.jump(target)
        clock.advance(1)
        #expect(abs(h.screenTop(of: item)! + CGFloat(offset)) <= 0.5)
        for delta in [86.0, -40.0] {
            // Re-configured without keeping the top (the hold does that): with 10 pt of the row left
            // on screen UIKit moves the offset itself inside its layout pass; the hold puts it back.
            h.setHeight(ofRow: item, to: h.storedHeight(ofRow: item) + delta)
            h.layout()
            h.setHeight(ofRow: item - 1, to: h.storedHeight(ofRow: item - 1) + delta)
            h.layout()
            #expect(h.controller.isHolding, "\(window) \(into) \(delta)")
            #expect(h.controller.frame(of: item)!.height == h.storedHeight(ofRow: item))
            #expect(abs(h.screenTop(of: item)! + CGFloat(offset)) <= 0.5, "\(window) \(into) \(delta): \(h.screenTop(of: item)!)")
            clock.advance(1)
            #expect(h.controller.currentPosition() == target)
        }
        #expect(h.positions == [target], "reported \(h.positions)")
    }

    @Test("UIKit applying an offset adjustment in a layout invalidation outside the layout pass (as it does from the focus system) does not end the hold")
    func invalidationOutsideThePassKeepsTheHold() async {
        let h = ReaderListHarness(content: await content())
        defer { h.close(); files.close() }
        h.jump(ReadingPosition(chapter: 25, paragraph: 60, offset: 37))
        let held = h.list.contentOffset.y
        let layout = h.list.collectionViewLayout as! ReaderListLayout
        let kind = ReaderListLayout.invalidationContextClass as! UICollectionViewLayoutInvalidationContext.Type
        let context = kind.init()
        context.contentOffsetAdjustment.y = 30
        layout.invalidateLayout(with: context)
        #expect(h.list.contentOffset.y == held + 30, "UIKit applied it at once")
        #expect(h.controller.isHolding)
        h.layout()
        #expect(h.controller.isHolding)
        #expect(abs(h.screenTop(of: row(h, 25, 60))! + 37) <= 1)
    }

    @Test("a jump while the list decelerates first stops it: the offset is set where it is, then the jump places the list")
    func jumpStopsDeceleration() async {
        let h = ReaderListHarness(content: await content())
        defer { h.close(); files.close() }
        h.jump(ReadingPosition(chapter: 25, paragraph: 60, offset: 37))
        endHold(h)
        let here = h.controller.currentPosition()
        // A jump to where the list already is writes nothing at rest…
        var writes = h.controller.place.offsetWrites
        h.jump(here)
        #expect(h.controller.place.offsetWrites == writes)
        endHold(h)
        // …and one write (the stop) while the list decelerates.
        h.controller.place.deceleratingOverride = true
        writes = h.controller.place.offsetWrites
        h.jump(here)
        h.controller.place.deceleratingOverride = nil
        #expect(h.controller.place.offsetWrites == writes + 1)
        #expect(h.controller.isHolding)
        #expect(samePlace(topOnScreen(h), here))
    }

    /// The book of the hold tests: 10 × 60 paragraphs, rows `60 + (row × 37) mod 120` pt.
    private func storedHarness(_ window: String, _ clock: ManualClock) async -> ReaderListHarness {
        let book = makeBook((0..<10).map { c in (title: "C\(c)", paragraphs: prose(60, chapter: c), images: [ChapterImage]()) })
        return ReaderListHarness(
            content: await content(book, showIllustrations: false),
            size: window == "tablet" ? ReaderListHarness.tablet : ReaderListHarness.phone, clock: clock,
            rowHeight: { 60 + CGFloat(($0 * 37) % 120) })
    }

    @Test("during a hold, two batches of changes with no layout between them, the target row 10 pt on screen: the hold runs on, its target on top, only the target reported",
          arguments: ["phone", "tablet"])
    func holdSurvivesBatchesWithoutLayout(window: String) async {
        let clock = ManualClock()
        let h = await storedHarness(window, clock)
        defer { h.close(); files.close() }
        let item = row(h, 5, 30)
        let offset = Int(h.storedHeight(ofRow: item)) - 10
        let target = ReadingPosition(chapter: 5, paragraph: 30, offset: offset)
        h.jump(target)
        clock.advance(1)
        h.setHeights([item: h.storedHeight(ofRow: item) + 86, item + 1: h.storedHeight(ofRow: item + 1) + 40])
        h.setHeights([item: h.storedHeight(ofRow: item) + 55, item + 2: h.storedHeight(ofRow: item + 2) - 20])
        #expect(h.controller.isHolding, "\(window): the hold survived the second batch")
        #expect(abs(h.screenTop(of: item)! + CGFloat(offset)) <= 0.5, "\(window): \(h.screenTop(of: item)!)")
        h.layout()
        clock.advance(1)
        #expect(h.controller.isHolding)
        #expect(abs(h.screenTop(of: item)! + CGFloat(offset)) <= 0.5)
        #expect(h.positions == [target], "\(window): reported \(h.positions)")
    }

    @Test("a hold that expires right after a change leaves the top where the hold had it",
          arguments: ["phone", "tablet"])
    func holdExpiringAfterAChange(window: String) async {
        let clock = ManualClock()
        let h = await storedHarness(window, clock)
        defer { h.close(); files.close() }
        let item = row(h, 5, 30)
        let offset = Int(h.storedHeight(ofRow: item)) - 10
        let target = ReadingPosition(chapter: 5, paragraph: 30, offset: offset)
        h.jump(target)
        clock.advance(9.9)
        h.setHeight(ofRow: item, to: h.storedHeight(ofRow: item) + 86)
        clock.advance(0.2)  // the hold's deadline passes before any other layout
        #expect(!h.controller.isHolding)
        h.layout()
        #expect(abs(h.screenTop(of: item)! + CGFloat(offset)) <= 0.5, "\(window): \(h.screenTop(of: item)!)")
        clock.advance(1)
        #expect(h.controller.currentPosition() == target)
    }

    @Test("ruling R2 during a hold: the target 60 pt into a 75 pt row that becomes 35 pt — the hold keeps the row's last point at the top, offset 34",
          arguments: ["phone", "tablet"])
    func holdTargetRowShrinksPastItsOffset(window: String) async {
        let clock = ManualClock()
        let h = await storedHarness(window, clock)
        defer { h.close(); files.close() }
        let item = row(h, 5, 30)
        h.setHeight(ofRow: item, to: 75)
        h.layout()
        h.jump(ReadingPosition(chapter: 5, paragraph: 30, offset: 60))
        clock.advance(1)
        h.setHeight(ofRow: item, to: 35)
        h.layout()
        #expect(h.controller.isHolding)
        let top = h.list.contentOffset.y
        #expect(abs(h.controller.frame(of: item)!.maxY - top - 1) <= 0.5, "\(window): bottom \(h.controller.frame(of: item)!.maxY - top)")
        #expect(h.controller.currentPosition() == ReadingPosition(chapter: 5, paragraph: 30, offset: 34))
    }
}

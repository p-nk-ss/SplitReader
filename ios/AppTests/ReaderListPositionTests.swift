import MirrolitCore
import Testing
import UIKit
@testable import Mirrolit

/// The reader list's position reports: none before the place is decided, debounced 300 ms,
/// distinct, flushed on demand.
@MainActor
struct ReaderListPositionTests {
    private let files: ReaderTestFiles
    private let book: Book

    init() throws {
        files = try ReaderTestFiles()
        book = generatedBook(files: files)
    }

    private func harness(_ clock: any ReaderListClock) async -> ReaderListHarness {
        ReaderListHarness(
            content: await ReaderContent.make(book: book, showIllustrations: true, sizes: PictureSizes()), clock: clock)
    }

    @Test("nothing is reported before jump or startAtTop")
    func unplaced() async {
        let clock = ManualClock()
        let h = await harness(clock)
        defer { h.close(); files.close() }
        h.list.contentOffset.y = 2_000
        h.layout()
        clock.advance(1)
        h.controller.flushPosition()
        #expect(h.positions.isEmpty)
        h.controller.startAtTop()
        clock.advance(1)
        #expect(h.positions == [topOnScreen(h)])
    }

    @Test("the restore jump's own position is the first report, never (0,0,0)")
    func restoreFirst() async {
        let clock = ManualClock()
        let h = await harness(clock)
        defer { h.close(); files.close() }
        clock.advance(1)
        h.jump(ReadingPosition(chapter: 25, paragraph: 60, offset: 37))
        clock.advance(1)
        #expect(h.positions == [ReadingPosition(chapter: 25, paragraph: 60, offset: 37)])
    }

    @Test("a restore jump asked before the list has a size is applied at its first layout and reported first")
    func jumpBeforeLayout() async throws {
        let clock = ManualClock()
        let content = await ReaderContent.make(book: book, showIllustrations: true, sizes: PictureSizes())
        let controller = ReaderListController(content: content, appearance: .defaults, clock: clock)
        var reports: [ReadingPosition] = []
        controller.onPositionChanged = { reports.append($0) }
        controller.jump(ReaderJump(position: ReadingPosition(chapter: 25, paragraph: 60, offset: 37)))
        defer { files.close() }
        // The window is made by the bench, after the jump; its one layout is synchronous, as before.
        try await HostedTree.host(controller, size: ReaderListHarness.phone, key: true) { tree in
            tree.window.layoutIfNeeded()
            clock.advance(1)
            #expect(reports == [ReadingPosition(chapter: 25, paragraph: 60, offset: 37)])
            let row = content.index.itemIndexOf(chapter: 25, paragraph: 60)
            #expect(abs(controller.frame(of: row)!.minY + 37 - controller.collectionView.contentOffset.y) <= 1)
        }
    }

    @Test("startAtTop before the view exists does not trap; the first layout reports the start")
    func startAtTopBeforeLoad() async throws {
        let clock = ManualClock()
        let content = await ReaderContent.make(book: book, showIllustrations: true, sizes: PictureSizes())
        let controller = ReaderListController(content: content, appearance: .defaults, clock: clock)
        var reports: [ReadingPosition] = []
        controller.onPositionChanged = { reports.append($0) }
        controller.startAtTop()
        controller.flushPosition()
        #expect(!controller.isViewLoaded)
        defer { files.close() }
        try await HostedTree.host(controller, size: ReaderListHarness.phone, key: true) { tree in
            tree.window.layoutIfNeeded()
            clock.advance(1)
            #expect(reports == [.START])
        }
    }

    @Test("a scroll reports once, 300 ms after it stops")
    func scrollDebounced() async {
        let clock = ManualClock()
        let h = await harness(clock)
        defer { h.close(); files.close() }
        h.controller.startAtTop()
        clock.advance(1)
        #expect(h.positions == [.START])
        for _ in 0..<5 {
            h.drag(by: 150)
            clock.advance(0.1)
        }
        #expect(h.positions.count == 1)
        clock.advance(0.19)  // 0.29 s after the last move
        #expect(h.positions.count == 1)
        clock.advance(0.02)
        #expect(h.positions == [.START, topOnScreen(h)])
        clock.advance(5)
        #expect(h.positions.count == 2)
    }

    @Test("the real clock reports 300 ms after the change, not before")
    func realTimer() async {
        let h = await harness(SystemReaderListClock())
        defer { h.close(); files.close() }
        let start = Date()
        h.jump(ReadingPosition(chapter: 3, paragraph: 4, offset: 5))
        // No signal, and no seam can give one: this test is about the real clock itself (half its delay
        // has passed, nothing yet).
        await settle(.milliseconds(150))
        #expect(h.positions.isEmpty)
        #expect(await h.wait(seconds: 2) { !h.positions.isEmpty })
        #expect(Date().timeIntervalSince(start) >= 0.3)
        #expect(h.positions == [ReadingPosition(chapter: 3, paragraph: 4, offset: 5)])
    }

    @Test("flushPosition reports a waiting change at once and nothing when none waits")
    func flush() async {
        let clock = ManualClock()
        let h = await harness(clock)
        defer { h.close(); files.close() }
        h.controller.startAtTop()
        clock.advance(1)
        h.drag(by: 500)
        h.controller.flushPosition()
        #expect(h.positions == [.START, topOnScreen(h)])
        h.controller.flushPosition()
        clock.advance(1)
        #expect(h.positions.count == 2)
    }

    @Test("a flush at a size not laid out yet sends the last place seen, not what the new size shows (spec D1)")
    func flushAtNewSize() async {
        let clock = ManualClock()
        let h = await harness(clock)
        defer { h.close(); files.close() }
        h.controller.startAtTop()
        clock.advance(1)
        h.drag(by: 500)
        let seen = topOnScreen(h)
        // Another size and place, before the controller's own layout re-jumps to the place seen.
        h.list.bounds = CGRect(x: 0, y: h.list.bounds.minY + 400, width: h.list.bounds.width, height: 500)
        #expect(topOnScreen(h) != seen)
        h.controller.flushPosition()
        #expect(h.positions == [.START, seen])
        h.controller.flushPosition()
        #expect(h.positions == [.START, seen])
    }

    @Test("another book starts unplaced: no jump to the old book's place, nothing reported until placed")
    func anotherBook() async {
        let clock = ManualClock()
        let h = await harness(clock)
        defer { h.close(); files.close() }
        h.jump(ReadingPosition(chapter: 25, paragraph: 60, offset: 37))
        clock.advance(1)
        var other = makeBook((0..<3).map { c in (title: "C\(c)", paragraphs: prose(30, chapter: c), images: []) })
        other.filePath = "other-book"
        h.update(content: await ReaderContent.make(book: other, showIllustrations: true, sizes: PictureSizes()), appearance: .defaults)
        clock.advance(1)
        h.controller.flushPosition()
        #expect(!h.controller.isHolding)
        #expect(h.positions == [ReadingPosition(chapter: 25, paragraph: 60, offset: 37)])
        h.controller.startAtTop()
        h.layout()
        #expect(h.list.contentOffset.y == 0)
        h.controller.flushPosition()
        #expect(h.positions == [ReadingPosition(chapter: 25, paragraph: 60, offset: 37), .START])
    }

    @Test("a masthead or a picture on top reports the paragraph below with offset 0")
    func mastheadOrPictureOnTop() async {
        let clock = ManualClock()
        let h = await harness(clock)
        defer { h.close(); files.close() }
        h.controller.startAtTop()
        let rows = h.controller.content.index.rows
        let masthead = h.controller.content.index.chapterStartItem(1)
        let picture = rows.indices.first { if case .image = rows[$0] { true } else { false } }!
        for (row, name) in [(masthead, "masthead"), (picture, "picture")] {
            // Bring the row near the top, then put the top edge 5 pt into it.
            h.list.contentOffset.y = h.controller.frame(of: row)!.minY
            h.layout()
            h.list.contentOffset.y = h.controller.frame(of: row)!.minY + 5
            h.layout()
            h.controller.flushPosition()
            let below = rows[(row + 1)...].first { if case .paragraph = $0 { true } else { false } }!
            guard case let .paragraph(c, p) = below else { return }
            #expect(h.positions.last == ReadingPosition(chapter: c, paragraph: p), "\(name)")
        }
    }

    /// Two long chapters, then a last one of a single paragraph: shorter than the screen.
    private static let shortLastChapter = makeBook([
        ("C0", prose(40, chapter: 0), []), ("C1", prose(40, chapter: 1), []), ("C2", prose(1, chapter: 2), []),
    ])

    @Test("a jump the list cannot bring to the top (a last chapter shorter than the screen) reports the row on top while the hold runs",
          arguments: ["phone", "tablet"])
    func unreachableTargetReportsTop(window: String) async {
        let clock = ManualClock()
        let content = await ReaderContent.make(book: Self.shortLastChapter, showIllustrations: true, sizes: PictureSizes())
        let h = ReaderListHarness(
            content: content, size: window == "tablet" ? ReaderListHarness.tablet : ReaderListHarness.phone, clock: clock)
        defer { h.close(); files.close() }
        h.jump(ReadingPosition(chapter: 2, paragraph: 0), atChapterStart: true)
        clock.advance(1)
        #expect(h.controller.isHolding)
        let onScreen = topOnScreen(h)
        #expect(onScreen.chapter == 1, "the list is clamped at its end: chapter 1 is on top, \(onScreen)")
        #expect(samePlace(h.controller.currentPosition(), onScreen), "\(h.controller.currentPosition()) vs \(onScreen)")
        #expect(h.positions.count == 1 && samePlace(h.positions[0], onScreen), "reported \(h.positions), on screen \(onScreen)")
    }

    @Test("a jump the list can bring to the top still reports its target while the hold runs")
    func reachableTargetReportsTarget() async {
        let clock = ManualClock()
        let content = await ReaderContent.make(book: Self.shortLastChapter, showIllustrations: true, sizes: PictureSizes())
        let h = ReaderListHarness(content: content, clock: clock)
        defer { h.close(); files.close() }
        h.jump(ReadingPosition(chapter: 1, paragraph: 3, offset: 12))
        clock.advance(1)
        #expect(h.controller.isHolding)
        #expect(h.positions == [ReadingPosition(chapter: 1, paragraph: 3, offset: 12)])
        // UIKit moves the offset itself (inside its layout pass): the target is still what is reported.
        h.moveInsideLayoutPass(by: 80)
        clock.advance(1)
        #expect(h.positions == [ReadingPosition(chapter: 1, paragraph: 3, offset: 12)], "reported \(h.positions)")
    }
}

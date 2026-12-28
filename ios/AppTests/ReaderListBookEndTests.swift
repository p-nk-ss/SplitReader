import MirrolitCore
import Testing
import UIKit
@testable import Mirrolit

/// The end of the book on the real list (the `ReaderStatusFooterTest` cases the Core tests of
/// `bookEndAfter` could not hold): the last row's bottom on screen, after a scroll, anchored.
@MainActor
struct ReaderListBookEndTests {
    private static let book = makeBook((0..<3).map { c in (title: "C\(c)", paragraphs: prose(20, chapter: c), images: []) })

    /// The book laid out screen by screen to its end before the place is decided (no end state
    /// yet), so every row has its real height and no frame moves later; then started at the top.
    private func harness() async -> ReaderListHarness {
        let content = await ReaderContent.make(book: Self.book, showIllustrations: true, sizes: PictureSizes())
        let h = ReaderListHarness(content: content, clock: ManualClock())
        var y: CGFloat = 0
        while y < h.maxOffset {
            y = min(h.maxOffset, y + h.list.bounds.height / 2)
            h.list.contentOffset.y = y
            h.layout()
        }
        h.list.contentOffset.y = 0
        h.layout()
        h.controller.startAtTop()
        h.layout()
        return h
    }

    /// The last book row (before the end padding).
    private func lastRow(_ h: ReaderListHarness) -> CGRect {
        h.controller.frame(of: h.controller.content.index.rows.count - 2)!
    }

    /// Scrolls (no hold is running) so the viewport ends at `y` in the content.
    private func scroll(_ h: ReaderListHarness, viewportEndAt y: CGFloat) {
        h.list.contentOffset.y = y - h.list.bounds.height
        h.layout()
    }

    @Test("the last row's bottom on screen enters the end")
    func enters() async {
        let h = await harness()
        defer { h.close() }
        let last = lastRow(h)
        #expect(h.bookEnds.isEmpty)
        scroll(h, viewportEndAt: last.maxY - 1)
        #expect(h.bookEnds.isEmpty)
        scroll(h, viewportEndAt: last.maxY)
        #expect(h.bookEnds == [true])
        #expect(h.controller.isAtBookEnd)
    }

    @Test("its first pixel is not enough")
    func firstPixel() async {
        let h = await harness()
        defer { h.close() }
        let last = lastRow(h)
        scroll(h, viewportEndAt: last.minY + 1)
        #expect(h.bookEnds.isEmpty)
        #expect(!h.controller.isAtBookEnd)
    }

    @Test("a one-screen book never ends")
    func oneScreen() async {
        let content = await ReaderContent.make(
            book: makeBook([("One", prose(1), [])]), showIllustrations: true, sizes: PictureSizes())
        let h = ReaderListHarness(content: content, clock: ManualClock())
        defer { h.close() }
        h.controller.startAtTop()
        h.layout()
        #expect(h.controller.frame(of: content.index.rows.count - 1)!.maxY < h.list.bounds.height)
        h.list.contentOffset.y = 0
        h.layout()
        #expect(h.bookEnds.isEmpty)
        // A bounce below the top (a rubber band at the bottom of a list that cannot scroll).
        h.list.contentOffset.y = 30
        h.layout()
        #expect(h.bookEnds.isEmpty)
        #expect(!h.controller.isAtBookEnd)
    }

    @Test("a hold that is off its target (corrections capped) does not enter the end")
    func noEndWhileOffTarget() async {
        let h = await harness()
        defer { h.close() }
        h.jump(ReadingPosition(chapter: 1, paragraph: 0))
        h.controller.place.corrections = ReaderListController.correctionsPerTurn
        h.controller.place.correctionsReset = true
        // UIKit moving the list to the end inside its layout pass, while the hold still wants chapter 1.
        h.moveInsideLayoutPass(by: h.maxOffset - h.list.contentOffset.y)
        #expect(h.controller.isHolding)
        #expect(h.bookEnds.isEmpty)
    }

    @Test("scrolling back above the anchor leaves it")
    func leaves() async {
        let h = await harness()
        defer { h.close() }
        scroll(h, viewportEndAt: lastRow(h).maxY + 10)
        #expect(h.bookEnds == [true])
        h.drag(by: -5)
        #expect(h.bookEnds == [true])  // the last row's bottom is still on screen
        h.drag(by: -10)
        #expect(h.bookEnds == [true, false])
    }

    @Test("a jump to the end into badly estimated rows enters the end once, never leaving it while the hold corrects")
    func jumpToEnd() async {
        let long = (0..<3).map { c in
            (title: "C\(c)", paragraphs: (0..<30).map { p in
                "\(c):\(p) " + String(repeating: "The miller's daughter watched the water carry leaves toward the sea. ", count: 22)
            }, images: [ChapterImage]())
        }
        let content = await ReaderContent.make(book: makeBook(long), showIllustrations: true, sizes: PictureSizes())
        let h = ReaderListHarness(content: content, clock: ManualClock())
        defer { h.close() }
        h.controller.place.jumpPasses = 1
        // 500 pt into the last paragraph (~880 pt tall): past the scrollable end, which clamps.
        h.controller.jump(ReaderJump(position: ReadingPosition(chapter: 2, paragraph: 29, offset: 500)))
        h.layout()
        #expect(abs(h.list.contentOffset.y - h.maxOffset) <= 0.5)
        #expect(h.bookEnds == [true])
    }

    @Test("another book shown at the end reports the end off, once (spec D3a)")
    func anotherBook() async {
        let h = await harness()
        defer { h.close() }
        scroll(h, viewportEndAt: lastRow(h).maxY)
        #expect(h.bookEnds == [true])
        var other = makeBook([("Other", prose(40), [])])
        other.filePath = "other-book"
        h.update(content: await ReaderContent.make(book: other, showIllustrations: true, sizes: PictureSizes()), appearance: .defaults)
        #expect(h.bookEnds == [true, false])
        #expect(!h.controller.isAtBookEnd)
        h.controller.startAtTop()
        h.layout()
        #expect(h.bookEnds == [true, false])
    }

    @Test("a shorter viewport after the end keeps it")
    func shorterViewport() async {
        let h = await harness()
        defer { h.close() }
        h.list.contentOffset.y = h.maxOffset
        h.layout()
        h.list.contentOffset.y = h.maxOffset
        h.layout()
        #expect(h.bookEnds == [true])
        h.resize(to: CGSize(width: ReaderListHarness.phone.width, height: 600))
        let last = h.controller.frame(of: h.controller.content.index.rows.count - 2)!
        #expect(last.maxY > h.list.contentOffset.y + h.list.bounds.height)  // its bottom is now below the list
        #expect(h.bookEnds == [true])
        #expect(h.controller.isAtBookEnd)
    }
}

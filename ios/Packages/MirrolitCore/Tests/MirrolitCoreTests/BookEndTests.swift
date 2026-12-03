import Foundation
import Testing
@testable import MirrolitCore

/// The `bookEndAfter` cases of `presentation/reader/ReaderStatusFooterTest.kt`. Kotlin passes the
/// visible items and looks for row `total - 2`; here the caller passes that row's bottom edge, or nil
/// when it is not visible. 100 rows, the last one the end padding; the viewport is 1000 pt tall.
@Suite struct BookEndTests {

    private func view(lastRowBottom: Double?, viewportEnd: Double = 1000, first: Int, offset: Int = 0) -> BookEndView {
        BookEndView(lastRowBottom: lastRowBottom, totalItems: 100, viewportEnd: viewportEnd,
                    scrolledDown: true, firstIndex: first, firstOffset: offset)
    }

    private let arrived = BookEnd.atEnd(anchorIndex: 97, anchorOffset: 0)

    @Test("the end is the bottom of the last row on screen")
    func bottomOnScreen() {
        // Rows 97 (0, 600) and 98 (600, 400): row 98 ends at 1000.
        #expect(bookEndAfter(.notAtEnd, view(lastRowBottom: 1000, first: 97)) == .atEnd(anchorIndex: 97, anchorOffset: 0))
    }

    @Test("the first lines of a long last paragraph are not the end")
    func longLastParagraph() {
        // Row 98 at 900, 700 tall.
        #expect(bookEndAfter(.notAtEnd, view(lastRowBottom: 1600, first: 97)) == .notAtEnd)
    }

    @Test("the row before the last on screen is not the end")
    func rowBeforeLast() {
        #expect(bookEndAfter(.notAtEnd, view(lastRowBottom: nil, first: 96)) == .notAtEnd)
    }

    @Test("opening the bars keeps the end, even when they push a short last line off screen")
    func barsKeepEnd() {
        #expect(bookEndAfter(arrived, view(lastRowBottom: nil, viewportEnd: 750, first: 97)) == arrived)
    }

    @Test("scrolling back from the end leaves it, even with the last row still on screen")
    func scrollingBackLeaves() {
        // Row 98 at 1000, 40 tall.
        #expect(bookEndAfter(arrived, view(lastRowBottom: 1040, first: 96)) == .notAtEnd)
        // Same row, a smaller offset into the anchor row also counts as back.
        #expect(bookEndAfter(.atEnd(anchorIndex: 97, anchorOffset: 30), view(lastRowBottom: 1040, first: 97, offset: 10)) == .notAtEnd)
    }

    @Test("a book that fits one screen, or was merely opened, is not finished")
    func fitsOneScreen() {
        let all = BookEndView(lastRowBottom: 400, totalItems: 3, viewportEnd: 1000, scrolledDown: false)
        #expect(bookEndAfter(.notAtEnd, all) == .notAtEnd)
        #expect(bookEndAfter(.atEnd(anchorIndex: 0, anchorOffset: 0), all) == .notAtEnd)
        let onlyPadding = BookEndView(lastRowBottom: nil, totalItems: 1, viewportEnd: 1000, scrolledDown: true)
        #expect(bookEndAfter(.notAtEnd, onlyPadding) == .notAtEnd)
        #expect(bookEndAfter(.atEnd(anchorIndex: 0, anchorOffset: 0), onlyPadding) == .notAtEnd)
    }

    @Test("arriving again moves the anchor to where the end was seen")
    func arrivingAgainMovesAnchor() {
        #expect(bookEndAfter(arrived, view(lastRowBottom: 900, first: 98, offset: 20)) == .atEnd(anchorIndex: 98, anchorOffset: 20))
    }
}

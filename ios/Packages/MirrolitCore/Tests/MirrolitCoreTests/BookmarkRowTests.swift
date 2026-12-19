import Foundation
import Testing
@testable import MirrolitCore

/// The Bookmarks sheet's rows (ReaderDialogs.kt:680-686) and `Bookmark.isAt`
/// (ReaderViewModel.kt:157-159).
@Suite struct BookmarkRowTests {

    private func book(_ chapters: [(title: String, paragraphs: [String])]) -> Book {
        Book(
            title: "T", author: "A",
            chapters: chapters.enumerated().map { i, c in
                Chapter(index: i, title: c.title, paragraphs: c.paragraphs)
            },
            filePath: "/b"
        )
    }

    private func mark(_ chapter: Int, _ paragraph: Int, id: Int64 = 1) -> Bookmark {
        Bookmark(id: id, bookUri: "uri", chapterIndex: chapter, paragraphIndex: paragraph, label: nil, createdAt: 0)
    }

    private func row(
        _ bookmark: Bookmark, in book: Book, sourceLocation: SourceLocation = #_sourceLocation
    ) throws -> BookmarkRow {
        let rows = BookmarkRow.rows([bookmark], in: book)
        #expect(rows.count == 1, sourceLocation: sourceLocation)
        return try #require(rows.first, sourceLocation: sourceLocation)
    }

    // MARK: Caption

    @Test("the caption is the chapter's title, the pilcrow and the paragraph counted from 1")
    func captionWithTitle() throws {
        let b = book([
            ("One", ["a"]),
            ("Two", ["b"]),
            ("Chapter 3 — The Long Crossing", ["p0", "p1", "p2", "p3", "p4", "p5"]),
        ])
        let r = try row(mark(2, 4), in: b)
        #expect(r.caption == "Chapter 3 — The Long Crossing · ¶ 5")
        #expect(r.chapterIndex == 2)
        #expect(r.paragraphIndex == 4)
    }

    @Test("a blank chapter title reads as \"Chapter N\"")
    func captionBlankTitle() throws {
        let b = book([("  ", ["first"])])
        #expect(try row(mark(0, 0), in: b).caption == "Chapter 1 · ¶ 1")
    }

    @Test("a chapter past the book's end still has a caption and has no preview")
    func chapterPastEnd() throws {
        let b = book([("A", ["a"]), ("B", ["b"]), ("C", ["c"])])
        let r = try row(mark(7, 2), in: b)
        #expect(r.caption == "Chapter 8 · ¶ 3")
        #expect(r.preview == "")
    }

    @Test("a paragraph past its chapter's end keeps the chapter's title and has no preview")
    func paragraphPastEnd() throws {
        let b = book([("Opening", ["a", "b"])])
        let r = try row(mark(0, 99), in: b)
        #expect(r.caption == "Opening · ¶ 100")
        #expect(r.preview == "")
    }

    @Test("a negative paragraph has no preview and does not trap")
    func negativeParagraph() throws {
        let b = book([("Opening", ["a", "b"])])
        #expect(try row(mark(0, -1), in: b).preview == "")
    }

    @Test("a negative chapter reads as missing and does not trap")
    func negativeChapter() throws {
        let b = book([("Opening", ["a", "b"])])
        let r = try row(mark(-1, 0), in: b)
        #expect(r.caption == "Chapter 0 · ¶ 1")
        #expect(r.preview == "")
    }

    // MARK: Preview

    @Test("a paragraph shorter than 80 units is shown whole, trimmed")
    func previewShort() throws {
        let b = book([("C", ["  Call me Ishmael.\n"])])
        #expect(try row(mark(0, 0), in: b).preview == "Call me Ishmael.")
    }

    @Test("the cut comes before the trim: two spaces and 100 \"a\" give 78 \"a\"")
    func previewCutThenTrim() throws {
        let b = book([("C", ["  " + String(repeating: "a", count: 100)])])
        #expect(try row(mark(0, 0), in: b).preview == String(repeating: "a", count: 78))
    }

    @Test("spaces at units 79-80 are trimmed off the cut")
    func previewTrailingSpacesAtCut() throws {
        let text = String(repeating: "b", count: 78) + "  " + String(repeating: "c", count: 20)
        let b = book([("C", [text])])
        #expect(try row(mark(0, 0), in: b).preview == String(repeating: "b", count: 78))
    }

    @Test("an emoji straddling the cut is dropped whole: 79 units")
    func previewEmojiAtCut() throws {
        let text = String(repeating: "a", count: 79) + "😀" + "tail"
        let b = book([("C", [text])])
        let preview = try row(mark(0, 0), in: b).preview
        #expect(preview.utf16.count == 79)
        #expect(preview == String(repeating: "a", count: 79))
    }

    // MARK: rows

    @Test("rows keep the input order and each bookmark's id")
    func rowsKeepOrder() {
        let b = book([("A", ["a0", "a1"]), ("B", ["b0"])])
        let input = [mark(1, 0, id: 30), mark(0, 1, id: 10), mark(0, 0, id: 20)]
        let rows = BookmarkRow.rows(input, in: b)
        #expect(rows.map(\.id) == [30, 10, 20])
        #expect(rows.map(\.preview) == ["b0", "a1", "a0"])
        #expect(rows.map(\.chapterIndex) == [1, 0, 0])
        #expect(rows.map(\.paragraphIndex) == [0, 1, 0])
    }

    @Test("1,000 bookmarks give 1,000 rows in order")
    func thousandRows() {
        let b = book([("A", (0..<1_000).map { "p\($0)" })])
        let input = (0..<1_000).map { mark(0, $0, id: Int64(5_000 - $0)) }
        let rows = BookmarkRow.rows(input, in: b)
        #expect(rows.count == 1_000)
        #expect(rows.map(\.id) == input.map(\.id))
        #expect(rows.map(\.preview) == (0..<1_000).map { "p\($0)" })
    }

    // MARK: isAt

    @Test("isAt compares chapter and paragraph and ignores the offset")
    func isAt() {
        let m = mark(1, 2)
        #expect(m.isAt(ReadingPosition(chapter: 1, paragraph: 2, offset: 0)))
        #expect(m.isAt(ReadingPosition(chapter: 1, paragraph: 2, offset: 300)))
        #expect(!m.isAt(ReadingPosition(chapter: 1, paragraph: 3, offset: 0)))
        #expect(!m.isAt(ReadingPosition(chapter: 0, paragraph: 2, offset: 0)))
    }
}

import Foundation
import Testing
@testable import MirrolitCore

/// Two chapters with inline + trailing illustrations. Row order (illustrations on):
///
///  0 masthead 0
///  1 p 0.0
///  2 img 0.0      (anchored at p1 -> just before it)
///  3 p 0.1
///  4 p 0.2
///  5 img 0.1      (anchorParagraph == count -> trailing)
///  6 masthead 1
///  7 img 1.0      (anchored at p0)
///  8 p 1.0
///  9 p 1.1
/// 10 end padding
private let illustrated = Book(
    title: "T", author: "A",
    chapters: [
        Chapter(
            index: 0, title: "One", paragraphs: ["a", "b", "c"],
            images: [
                ChapterImage(anchorParagraph: 1, path: "/img/inline.png"),
                ChapterImage(anchorParagraph: 3, path: "/img/trailing.png"),
            ]
        ),
        Chapter(
            index: 1, title: "Two", paragraphs: ["d", "e"],
            images: [ChapterImage(anchorParagraph: 0, path: "/img/lead.png")]
        ),
    ],
    filePath: "/x"
)

private func pos(_ chapter: Int, _ paragraph: Int, _ offset: Int = 0) -> ReadingPosition {
    ReadingPosition(chapter: chapter, paragraph: paragraph, offset: offset)
}

private func pair(_ p: (chapter: Int, paragraph: Int)) -> [Int] { [p.chapter, p.paragraph] }
private func pair(_ p: (item: Int, offset: Int)) -> [Int] { [p.item, p.offset] }

/// A port of `presentation/reader/BookItemIndexTest.kt`; the emitted keys are `rows`.
@Suite struct BookItemIndexTests {

    private let index = BookItemIndex(book: illustrated, showIllustrations: true)

    @Test("every paragraph item maps back to its own coordinate in both directions")
    func paragraphsRoundTrip() {
        for (itemIndex, row) in index.rows.enumerated() {
            guard case let .paragraph(chapter, paragraph) = row else { continue }
            #expect(pair(index.paragraphAtOrAfter(itemIndex)) == [chapter, paragraph], "atOrAfter(\(row))")
            #expect(pair(index.paragraphAtOrBefore(itemIndex)) == [chapter, paragraph], "atOrBefore(\(row))")
        }
    }

    @Test("a chapter jump targets the masthead, a position jump its paragraph, and both save the same position")
    func chapterAndPositionJumps() {
        // Chapter 1: masthead 6, lead picture 7, first paragraph 8.
        #expect(pair(index.scrollTargetOf(ReaderJump(position: pos(1, 0, 0), atChapterStart: true))) == [6, 0])
        #expect(pair(index.scrollTargetOf(ReaderJump(position: pos(1, 0, 12)))) == [8, 12])
        // The masthead names the chapter's first paragraph (ADR 0001): what gets saved after the jump.
        #expect(index.positionAt(itemIndex: 6, itemOffset: 0) == pos(1, 0, 0))
        // A chapter the book does not have clamps instead of throwing.
        #expect(pair(index.scrollTargetOf(ReaderJump(position: pos(9, 0, 0), atChapterStart: true))) == [6, 0])
    }

    @Test("an inline image above a paragraph does not shift the reported window")
    func inlineImageNoShift() {
        #expect(pair(index.paragraphAtOrAfter(3)) == [0, 1])
        #expect(pair(index.paragraphAtOrBefore(3)) == [0, 1])
    }

    @Test("an image item resolves to its anchor paragraph looking down and the previous one looking up")
    func imageItemResolves() {
        #expect(pair(index.paragraphAtOrAfter(2)) == [0, 1])
        #expect(pair(index.paragraphAtOrBefore(2)) == [0, 0])
    }

    @Test("a masthead resolves to the chapter's first paragraph looking down and the previous chapter's last looking up")
    func mastheadResolves() {
        #expect(pair(index.paragraphAtOrAfter(6)) == [1, 0])
        #expect(pair(index.paragraphAtOrBefore(6)) == [0, 2])
    }

    @Test("book edges clamp instead of running off the ends")
    func edgesClamp() {
        #expect(pair(index.paragraphAtOrBefore(0)) == [0, 0])
        #expect(pair(index.paragraphAtOrAfter(10)) == [1, 1])
        #expect(pair(index.paragraphAtOrBefore(10)) == [1, 1])
    }

    @Test("a trailing image belongs to the gap between chapters")
    func trailingImageGap() {
        #expect(pair(index.paragraphAtOrAfter(5)) == [1, 0])
        #expect(pair(index.paragraphAtOrBefore(5)) == [0, 2])
    }

    @Test("itemIndexOf lands exactly on the paragraph's real item for bookmark jumps")
    func itemIndexOfLands() {
        #expect(index.rows[index.itemIndexOf(chapter: 0, paragraph: 1)] == .paragraph(chapter: 0, paragraph: 1))
        #expect(index.rows[index.itemIndexOf(chapter: 0, paragraph: 2)] == .paragraph(chapter: 0, paragraph: 2))
        #expect(index.rows[index.itemIndexOf(chapter: 1, paragraph: 0)] == .paragraph(chapter: 1, paragraph: 0))
        #expect(index.rows[index.itemIndexOf(chapter: 1, paragraph: 1)] == .paragraph(chapter: 1, paragraph: 1))
    }

    @Test("illustrations off collapses the image items out of the arithmetic")
    func illustrationsOff() {
        let plain = BookItemIndex(book: illustrated, showIllustrations: false)
        #expect(plain.rows[plain.itemIndexOf(chapter: 0, paragraph: 1)] == .paragraph(chapter: 0, paragraph: 1))
        #expect(plain.rows[plain.itemIndexOf(chapter: 1, paragraph: 1)] == .paragraph(chapter: 1, paragraph: 1))
        let p10 = plain.rows.firstIndex(of: .paragraph(chapter: 1, paragraph: 0))!
        #expect(pair(plain.paragraphAtOrAfter(p10)) == [1, 0])
    }

    @Test("an empty chapter is skipped through in both directions")
    func emptyChapterSkipped() {
        let withEmpty = Book(
            title: "T", author: "A",
            chapters: [
                Chapter(index: 0, title: "One", paragraphs: ["a"]),
                Chapter(index: 1, title: "Hollow", paragraphs: []),
                Chapter(index: 2, title: "Three", paragraphs: ["b"]),
            ],
            filePath: "/x"
        )
        let idx = BookItemIndex(book: withEmpty, showIllustrations: true)
        // Rows: 0 masthead 0, 1 p 0.0, 2 masthead 1, 3 masthead 2, 4 p 2.0, 5 end padding
        #expect(pair(idx.paragraphAtOrAfter(2)) == [2, 0])
        #expect(pair(idx.paragraphAtOrBefore(2)) == [0, 0])
    }

    @Test("positionAt on a paragraph item keeps the pixel offset")
    func positionAtParagraphKeepsOffset() {
        #expect(index.positionAt(itemIndex: 1, itemOffset: 37) == pos(0, 0, 37))
        #expect(index.positionAt(itemIndex: 3, itemOffset: 12) == pos(0, 1, 12))
        #expect(index.positionAt(itemIndex: 8, itemOffset: 5) == pos(1, 0, 5))
    }

    @Test("positionAt on a masthead or image names the first paragraph below it, offset zero")
    func positionAtNonParagraph() {
        #expect(index.positionAt(itemIndex: 0, itemOffset: 90) == pos(0, 0, 0))
        #expect(index.positionAt(itemIndex: 2, itemOffset: 90) == pos(0, 1, 0))
        #expect(index.positionAt(itemIndex: 5, itemOffset: 90) == pos(1, 0, 0))
        #expect(index.positionAt(itemIndex: 6, itemOffset: 90) == pos(1, 0, 0))
        #expect(index.positionAt(itemIndex: 7, itemOffset: 90) == pos(1, 0, 0))
    }

    @Test("positionAt past the last paragraph clamps to it")
    func positionAtPastEnd() {
        #expect(index.positionAt(itemIndex: 10, itemOffset: 90) == pos(1, 1, 0))
        #expect(index.positionAt(itemIndex: 99, itemOffset: 90) == pos(1, 1, 0))
    }

    @Test("chapterStartItem is the masthead item, clamped to the book")
    func chapterStartClamped() {
        #expect(index.rows[index.chapterStartItem(0)] == .masthead(chapter: 0))
        #expect(index.rows[index.chapterStartItem(1)] == .masthead(chapter: 1))
        #expect(index.rows[index.chapterStartItem(7)] == .masthead(chapter: 1))
        #expect(index.rows[index.chapterStartItem(-1)] == .masthead(chapter: 0))
    }

    @Test("itemIndexOf a missing paragraph lands on its chapter's masthead, not the book start")
    func missingParagraphLandsOnMasthead() {
        #expect(index.rows[index.itemIndexOf(chapter: 1, paragraph: 99)] == .masthead(chapter: 1))
    }

    @Test("an empty chapter resolves to its own masthead and to the next paragraph below")
    func emptyChapterOwnMasthead() {
        var first = illustrated.chapters[0]
        first.images = []
        let book = Book(
            title: "T", author: "A",
            chapters: [
                first,
                Chapter(index: 1, title: "Plates", paragraphs: []),
                Chapter(index: 2, title: "Three", paragraphs: ["x"]),
            ],
            filePath: "/x"
        )
        // 0 masthead 0, 1..3 p 0.*, 4 masthead 1, 5 masthead 2, 6 p 2.0, 7 end padding
        let idx = BookItemIndex(book: book, showIllustrations: true)
        #expect(idx.chapterStartItem(1) == 4)
        #expect(idx.itemIndexOf(chapter: 1, paragraph: 0) == 4)
        #expect(idx.positionAt(itemIndex: 4, itemOffset: 10) == pos(2, 0, 0))
    }

    // MARK: iOS cases

    @Test("positionAt clamps an index past the last row and a negative one")
    func positionAtClampsBothEnds() {
        #expect(index.positionAt(itemIndex: 11, itemOffset: 40) == pos(1, 1, 0))
        #expect(index.positionAt(itemIndex: Int.max, itemOffset: 40) == pos(1, 1, 0))
        #expect(index.positionAt(itemIndex: -1, itemOffset: 40) == pos(0, 0, 0))
        #expect(index.positionAt(itemIndex: Int.min, itemOffset: 40) == pos(0, 0, 0))
        #expect(pair(index.paragraphAtOrBefore(-5)) == [0, 0])
        #expect(pair(index.paragraphAtOrAfter(500)) == [1, 1])
    }

    @Test("a book with no chapters has one row, the end padding, and every position is START")
    func bookWithNoChapters() {
        let empty = BookItemIndex(book: Book(title: "T", author: "A", chapters: [], filePath: "/x"), showIllustrations: true)
        #expect(empty.rows == [.endPadding])
        #expect(empty.positionAt(itemIndex: 0, itemOffset: 30) == .START)
        #expect(empty.positionAt(itemIndex: 3, itemOffset: 30) == .START)
        #expect(empty.positionAt(itemIndex: -3, itemOffset: 30) == .START)
        #expect(empty.chapterStartItem(4) == 0)
        #expect(empty.itemIndexOf(chapter: 2, paragraph: 2) == 0)
        #expect(pair(empty.scrollTargetOf(ReaderJump(position: pos(3, 3, 9)))) == [0, 9])
        #expect(pair(empty.paragraphAtOrAfter(0)) == [0, 0])
        #expect(pair(empty.paragraphAtOrBefore(0)) == [0, 0])
    }

    @Test("a chapter with no paragraphs contributes its masthead and its pictures only")
    func chapterWithNoParagraphs() {
        let book = Book(
            title: "T", author: "A",
            chapters: [
                Chapter(index: 0, title: "Plates", paragraphs: [], images: [
                    ChapterImage(anchorParagraph: 0, path: "/a.png"),
                    ChapterImage(anchorParagraph: 0, path: "/b.png"),
                ]),
                Chapter(index: 1, title: "Text", paragraphs: ["x"]),
            ],
            filePath: "/x"
        )
        let idx = BookItemIndex(book: book, showIllustrations: true)
        #expect(idx.rows == [
            .masthead(chapter: 0), .image(chapter: 0, image: 0), .image(chapter: 0, image: 1),
            .masthead(chapter: 1), .paragraph(chapter: 1, paragraph: 0), .endPadding,
        ])
        #expect(idx.positionAt(itemIndex: 1, itemOffset: 50) == pos(1, 0, 0))
        let off = BookItemIndex(book: book, showIllustrations: false)
        #expect(off.rows == [.masthead(chapter: 0), .masthead(chapter: 1), .paragraph(chapter: 1, paragraph: 0), .endPadding])
    }

    @Test("keepingImages drops pictures and leaves every paragraph index as it was")
    func keepingImagesKeepsParagraphs() {
        let kept = illustrated.keepingImages { $0.path != "/img/inline.png" }
        #expect(kept.chapters.map(\.paragraphs) == illustrated.chapters.map(\.paragraphs))
        #expect(kept.chapters[0].images == [ChapterImage(anchorParagraph: 3, path: "/img/trailing.png")])
        #expect(kept.chapters[1].images == illustrated.chapters[1].images)
        #expect(kept.title == illustrated.title && kept.filePath == illustrated.filePath)
        let idx = BookItemIndex(book: kept, showIllustrations: true)
        #expect(idx.rows == [
            .masthead(chapter: 0), .paragraph(chapter: 0, paragraph: 0), .paragraph(chapter: 0, paragraph: 1),
            .paragraph(chapter: 0, paragraph: 2), .image(chapter: 0, image: 0),
            .masthead(chapter: 1), .image(chapter: 1, image: 0),
            .paragraph(chapter: 1, paragraph: 0), .paragraph(chapter: 1, paragraph: 1), .endPadding,
        ])
        let none = illustrated.keepingImages { _ in false }
        #expect(none.chapters.allSatisfy { $0.images.isEmpty })
        #expect(none.chapters.map(\.paragraphs) == illustrated.chapters.map(\.paragraphs))
    }
}

/// A port of `presentation/reader/BookItemsTest.kt`: the row order is asserted on `rows`.
@Suite struct BookItemsTests {

    /// One chapter, three paragraphs, an image anchored inline at p1 and one anchored past the end.
    private let oneChapter = Book(title: "T", author: "A", chapters: [illustrated.chapters[0]], filePath: "/x")

    @Test("an inline image is emitted before its anchor paragraph and a trailing one after the last")
    func inlineAndTrailing() {
        #expect(BookItemIndex(book: oneChapter, showIllustrations: true).rows == [
            .masthead(chapter: 0),
            .paragraph(chapter: 0, paragraph: 0),
            .image(chapter: 0, image: 0),
            .paragraph(chapter: 0, paragraph: 1),
            .paragraph(chapter: 0, paragraph: 2),
            .image(chapter: 0, image: 1),
            .endPadding,
        ])
    }

    @Test("no key is emitted twice")
    func noDuplicates() {
        let rows = BookItemIndex(book: oneChapter, showIllustrations: true).rows
        #expect(rows.count == Set(rows).count, "Duplicate rows: \(rows)")
    }

    @Test("illustrations off removes the image items entirely rather than emitting empty ones")
    func illustrationsOff() {
        #expect(BookItemIndex(book: oneChapter, showIllustrations: false).rows == [
            .masthead(chapter: 0),
            .paragraph(chapter: 0, paragraph: 0),
            .paragraph(chapter: 0, paragraph: 1),
            .paragraph(chapter: 0, paragraph: 2),
            .endPadding,
        ])
    }

    @Test("chapterStartItem names each chapter's emitted masthead")
    func chapterStartNamesMasthead() {
        var second = oneChapter.chapters[0]
        second.index = 1
        second.title = "Two"
        let book = Book(title: "T", author: "A", chapters: [oneChapter.chapters[0], second], filePath: "/x")
        let index = BookItemIndex(book: book, showIllustrations: true)
        #expect(index.rows[index.chapterStartItem(0)] == .masthead(chapter: 0))
        #expect(index.rows[index.chapterStartItem(1)] == .masthead(chapter: 1))
    }

    @Test("two images sharing one anchor both emit, in list order, with distinct keys")
    func sharedAnchor() {
        var chapter = oneChapter.chapters[0]
        chapter.images = [
            ChapterImage(anchorParagraph: 0, path: "/img/a.png"),
            ChapterImage(anchorParagraph: 0, path: "/img/b.png"),
        ]
        let book = Book(title: "T", author: "A", chapters: [chapter], filePath: "/x")
        #expect(BookItemIndex(book: book, showIllustrations: true).rows == [
            .masthead(chapter: 0),
            .image(chapter: 0, image: 0),
            .image(chapter: 0, image: 1),
            .paragraph(chapter: 0, paragraph: 0),
            .paragraph(chapter: 0, paragraph: 1),
            .paragraph(chapter: 0, paragraph: 2),
            .endPadding,
        ])
    }
}

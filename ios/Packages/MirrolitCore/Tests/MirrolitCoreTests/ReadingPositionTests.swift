import Foundation
import Testing
@testable import MirrolitCore

/// A port of `domain/model/ReadingPositionTest.kt`.
@Suite struct ReadingPositionTests {

    private func book(_ paragraphCounts: Int...) -> Book {
        Book(
            title: "T", author: "A",
            chapters: paragraphCounts.enumerated().map { i, n in
                Chapter(index: i, title: "C\(i)", paragraphs: (0..<n).map { "p\($0)" })
            },
            filePath: "/b"
        )
    }

    private func pos(_ chapter: Int, _ paragraph: Int, _ offset: Int = 0) -> ReadingPosition {
        ReadingPosition(chapter: chapter, paragraph: paragraph, offset: offset)
    }

    @Test("ordinal counts every paragraph of the chapters before it")
    func ordinal() {
        let b = book(3, 0, 2)
        #expect(b.paragraphOrdinal(pos(0, 0)) == 0)
        #expect(b.paragraphOrdinal(pos(0, 2)) == 2)
        #expect(b.paragraphOrdinal(pos(2, 1)) == 4) // 3 + 0 + 1
    }

    @Test("a position inside the book is returned unchanged, offset included")
    func insideUnchanged() {
        let p = pos(2, 1, 40)
        #expect(p.coercedTo(book(3, 0, 2)) == p)
    }

    @Test("a position past the book's end clamps to the last paragraph and drops the offset")
    func pastEndClamps() {
        #expect(pos(9, 9, 40).coercedTo(book(3, 0, 2)) == pos(2, 1, 0))
        #expect(pos(0, 7, 40).coercedTo(book(3, 0, 2)) == pos(0, 2, 0))
    }

    @Test("an empty chapter clamps to paragraph zero, and an empty book to START")
    func emptyChapterAndBook() {
        #expect(pos(1, 5).coercedTo(book(3, 0, 2)) == pos(1, 0, 0))
        #expect(pos(4, 4).coercedTo(book()) == ReadingPosition.START)
    }

    @Test("ordinal clamps an out-of-range position before counting")
    func ordinalClamps() {
        #expect(book(3, 0, 2).paragraphOrdinal(pos(9, 9)) == 4)
    }

    @Test("isAtStart skips empty leading chapters but not an offset or a later paragraph")
    func isAtStart() {
        let b = book(0, 3)
        #expect(b.isAtStart(pos(1, 0, 0)))
        #expect(!b.isAtStart(pos(1, 0, 5)))
        #expect(!b.isAtStart(pos(1, 1, 0)))
        #expect(book(3).isAtStart(ReadingPosition.START))
    }

    @Test("paragraphsAdvanced counts across chapters and never goes negative")
    func paragraphsAdvanced() {
        let b = book(3, 4)
        #expect(b.paragraphsAdvanced(from: pos(0, 2), to: pos(1, 1)) == 2) // ordinal 2 -> 4
        #expect(b.paragraphsAdvanced(from: pos(1, 1), to: pos(0, 0)) == 0)
    }

    @Test("progress is counted by paragraph, so a one-chapter book starts at 0")
    func progressByParagraph() {
        let b = book(10)
        #expect(b.progressAt(ReadingPosition.START) == 0)
        #expect(abs(b.progressAt(pos(0, 5)) - 0.5) <= 0.0001)
    }

    @Test("progress spans chapters")
    func progressSpansChapters() {
        #expect(abs(book(4, 6).progressAt(pos(1, 1)) - 0.5) <= 0.0001) // 5 of 10 before
    }

    @Test("an empty book has no progress")
    func emptyBookProgress() {
        #expect(book().progressAt(ReadingPosition.START) == 0)
    }
}

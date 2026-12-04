import Foundation

/// One row of the reader list. `image` is the picture's index in its chapter's `images`.
public enum ReaderRow: Hashable, Sendable {
    case masthead(chapter: Int)
    case image(chapter: Int, image: Int)
    case paragraph(chapter: Int, paragraph: Int)
    case endPadding
}

/// A request to move the list: to `position`, or to its chapter's masthead when `atChapterStart`.
/// A port of `ReaderJump` (ReaderUiState.kt).
public struct ReaderJump: Equatable, Sendable {
    public var position: ReadingPosition
    public var atChapterStart: Bool

    public init(position: ReadingPosition, atChapterStart: Bool = false) {
        self.position = position
        self.atChapterStart = atChapterStart
    }
}

/// The reader's row list and the only conversion between rows and Reading positions. A port of
/// `BookItemIndex` and `bookItems` (BookItems.kt): `rows` is `bookItems`' emission order, so the two
/// cannot drift apart. Per chapter: the masthead; then each paragraph, preceded by the pictures
/// anchored at it; then the pictures anchored at or past the paragraph count. The end padding last.
public struct BookItemIndex: Sendable {
    private struct Coordinate: Hashable, Sendable {
        let chapter: Int
        let paragraph: Int
    }

    public let rows: [ReaderRow]

    /// Row index of each chapter's masthead, by chapter.
    private let chapterStarts: [Int]
    /// Row index of each paragraph.
    private let itemByParagraph: [Coordinate: Int]
    /// For each row, the paragraph at or below it (the last paragraph past the book end).
    private let atOrAfter: [Coordinate?]
    /// For each row, the paragraph at or above it (the first paragraph before the book start).
    private let atOrBefore: [Coordinate?]
    /// The paragraph at each row; nil for a masthead, picture or the end padding.
    private let paragraphByItem: [Coordinate?]

    public init(book: Book, showIllustrations: Bool) {
        var rows: [ReaderRow] = []
        var starts: [Int] = []
        for (chapterIndex, chapter) in book.chapters.enumerated() {
            starts.append(rows.count)
            rows.append(.masthead(chapter: chapterIndex))
            let images = showIllustrations ? chapter.images : []
            for idx in chapter.paragraphs.indices {
                for (imgIdx, img) in images.enumerated() where img.anchorParagraph == idx {
                    rows.append(.image(chapter: chapterIndex, image: imgIdx))
                }
                rows.append(.paragraph(chapter: chapterIndex, paragraph: idx))
            }
            for (imgIdx, img) in images.enumerated() where img.anchorParagraph >= chapter.paragraphs.count {
                rows.append(.image(chapter: chapterIndex, image: imgIdx))
            }
        }
        rows.append(.endPadding)

        let byItem: [Coordinate?] = rows.map {
            if case let .paragraph(chapter, paragraph) = $0 { Coordinate(chapter: chapter, paragraph: paragraph) } else { nil }
        }
        var byParagraph: [Coordinate: Int] = [:]
        for (item, coordinate) in byItem.enumerated() {
            if let coordinate { byParagraph[coordinate] = item }
        }

        var after = [Coordinate?](repeating: nil, count: byItem.count)
        var next: Coordinate?
        for i in byItem.indices.reversed() {
            if let c = byItem[i] { next = c }
            after[i] = next
        }
        let last = byItem.last { $0 != nil } ?? nil
        after = after.map { $0 ?? last }

        var before = [Coordinate?](repeating: nil, count: byItem.count)
        var previous: Coordinate?
        for i in byItem.indices {
            if let c = byItem[i] { previous = c }
            before[i] = previous
        }
        let first = byItem.first { $0 != nil } ?? nil
        before = before.map { $0 ?? first }

        self.rows = rows
        self.chapterStarts = starts
        self.paragraphByItem = byItem
        self.itemByParagraph = byParagraph
        self.atOrAfter = after
        self.atOrBefore = before
    }

    /// Row index of paragraph `paragraph` in chapter `chapter`; its chapter's masthead if absent.
    public func itemIndexOf(chapter: Int, paragraph: Int) -> Int {
        itemByParagraph[Coordinate(chapter: chapter, paragraph: paragraph)] ?? chapterStartItem(chapter)
    }

    /// Where the list must scroll for `jump`: row index and offset into it.
    public func scrollTargetOf(_ jump: ReaderJump) -> (item: Int, offset: Int) {
        if jump.atChapterStart {
            (chapterStartItem(jump.position.chapter), 0)
        } else {
            (itemIndexOf(chapter: jump.position.chapter, paragraph: jump.position.paragraph), jump.position.offset)
        }
    }

    /// Row index of `chapter`'s masthead, clamped to the book (0 for a book with no chapters).
    public func chapterStartItem(_ chapter: Int) -> Int {
        chapterStarts.isEmpty ? 0 : chapterStarts[Self.clamped(chapter, chapterStarts.count)]
    }

    /// The Reading position for a list whose top row is `itemIndex`, scrolled `itemOffset` points
    /// into it. A paragraph row keeps the offset; a masthead, picture or the end padding names the
    /// first paragraph below it with offset 0 (CONTEXT.md). An index outside the rows clamps.
    public func positionAt(itemIndex: Int, itemOffset: Int) -> ReadingPosition {
        if paragraphByItem.indices.contains(itemIndex), let c = paragraphByItem[itemIndex] {
            return ReadingPosition(chapter: c.chapter, paragraph: c.paragraph, offset: itemOffset)
        }
        let (chapter, paragraph) = paragraphAtOrAfter(itemIndex)
        return ReadingPosition(chapter: chapter, paragraph: paragraph, offset: 0)
    }

    /// The paragraph shown at `itemIndex`, or the nearest one below it (clamped at the book's end).
    public func paragraphAtOrAfter(_ itemIndex: Int) -> (chapter: Int, paragraph: Int) {
        let c = atOrAfter[Self.clamped(itemIndex, atOrAfter.count)]
        return (c?.chapter ?? 0, c?.paragraph ?? 0)
    }

    /// The paragraph shown at `itemIndex`, or the nearest one above it (clamped at the book's start).
    public func paragraphAtOrBefore(_ itemIndex: Int) -> (chapter: Int, paragraph: Int) {
        let c = atOrBefore[Self.clamped(itemIndex, atOrBefore.count)]
        return (c?.chapter ?? 0, c?.paragraph ?? 0)
    }

    /// Kotlin's `coerceIn(indices)` for a non-empty table.
    private static func clamped(_ index: Int, _ count: Int) -> Int {
        min(max(index, 0), count - 1)
    }
}

public extension Book {
    /// The same book with only the pictures `keep` accepts. Paragraphs, and so every Reading
    /// position, are untouched: the reader leaves out a picture it cannot read this way.
    func keepingImages(_ keep: (ChapterImage) -> Bool) -> Book {
        var out = self
        out.chapters = chapters.map { chapter in
            var c = chapter
            c.images = chapter.images.filter(keep)
            return c
        }
        return out
    }
}

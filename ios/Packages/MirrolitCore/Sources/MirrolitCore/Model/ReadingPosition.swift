import Foundation

/// Where the reader is in a book (see CONTEXT.md "Reading position"): a chapter, a paragraph within
/// it (index into `Chapter.paragraphs`) and a pixel offset into that paragraph. Mastheads and
/// illustrations are never positions. A port of `ReadingPosition.kt` (docs/adr/0001).
public struct ReadingPosition: Equatable, Sendable {
    public var chapter: Int
    public var paragraph: Int
    public var offset: Int

    public init(chapter: Int, paragraph: Int, offset: Int = 0) {
        self.chapter = chapter
        self.paragraph = paragraph
        self.offset = offset
    }

    public static let START = ReadingPosition(chapter: 0, paragraph: 0, offset: 0)

    /// The nearest position that exists in `book`. Returns `self` when already valid. Otherwise
    /// clamps chapter and paragraph and drops the offset, which belonged to a different paragraph.
    public func coercedTo(_ book: Book) -> ReadingPosition {
        if book.chapters.isEmpty { return .START }
        let ch = min(max(chapter, 0), book.chapters.count - 1)
        let lastParagraph = max(book.chapters[ch].paragraphs.count - 1, 0)
        let p = min(max(paragraph, 0), lastParagraph)
        return ch == chapter && p == paragraph ? self : ReadingPosition(chapter: ch, paragraph: p, offset: 0)
    }
}

public extension Book {
    /// `position`'s paragraph counted through the whole book, from 0.
    func paragraphOrdinal(_ position: ReadingPosition) -> Int {
        let p = position.coercedTo(self)
        return chapters.prefix(p.chapter).reduce(0) { $0 + $1.paragraphs.count } + p.paragraph
    }

    /// True when `position` is the book's first paragraph with no scroll into it -- nothing read
    /// yet. Empty leading chapters don't count.
    func isAtStart(_ position: ReadingPosition) -> Bool {
        paragraphOrdinal(position) == 0 && position.offset == 0
    }

    /// Share of the book's paragraphs before `position`, 0...1 -- the reading progress shown in the
    /// reader's footer and on Library cards. Counted by paragraph, not chapter: by chapter, a
    /// one-chapter book read 100% on its first page (found on a device).
    func progressAt(_ position: ReadingPosition) -> Float {
        let total = chapters.reduce(0) { $0 + $1.paragraphs.count }
        return total == 0 ? 0 : Float(paragraphOrdinal(position)) / Float(total)
    }

    /// How far the reader moved from `from` to `to`, in paragraphs; going back counts as 0.
    func paragraphsAdvanced(from: ReadingPosition, to: ReadingPosition) -> Int {
        max(paragraphOrdinal(to) - paragraphOrdinal(from), 0)
    }
}

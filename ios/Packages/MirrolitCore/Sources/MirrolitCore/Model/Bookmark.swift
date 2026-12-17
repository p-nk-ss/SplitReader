import Foundation

/// A paragraph-level bookmark within a book (Bookmark.kt): coordinates only, no offset.
public struct Bookmark: Equatable, Hashable, Identifiable, Sendable {
    public let id: Int64
    /// The book's `books.uri`, its content key.
    public let bookUri: String
    public let chapterIndex: Int
    public let paragraphIndex: Int
    /// Never set by any UI (as Android): the column exists and nothing writes it.
    public let label: String?
    /// Epoch milliseconds.
    public let createdAt: Int64

    public init(id: Int64, bookUri: String, chapterIndex: Int, paragraphIndex: Int, label: String?, createdAt: Int64) {
        self.id = id
        self.bookUri = bookUri
        self.chapterIndex = chapterIndex
        self.paragraphIndex = paragraphIndex
        self.label = label
        self.createdAt = createdAt
    }

    /// Same chapter and paragraph; the offset is ignored (ReaderViewModel.kt:157-159).
    public func isAt(_ position: ReadingPosition) -> Bool {
        chapterIndex == position.chapter && paragraphIndex == position.paragraph
    }
}

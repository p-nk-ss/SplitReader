import Foundation

/// What one row of the Bookmarks sheet shows (ReaderDialogs.kt:680-686).
public struct BookmarkRow: Equatable, Identifiable, Sendable {
    /// The bookmark's id.
    public let id: Int64
    public let chapterIndex: Int
    public let paragraphIndex: Int
    /// "<chapter title> · ¶ <paragraphIndex + 1>".
    public let caption: String
    /// The paragraph's first 80 UTF-16 units, trimmed; "" when the paragraph does not exist.
    public let preview: String

    public init(id: Int64, chapterIndex: Int, paragraphIndex: Int, caption: String, preview: String) {
        self.id = id
        self.chapterIndex = chapterIndex
        self.paragraphIndex = paragraphIndex
        self.caption = caption
        self.preview = preview
    }

    /// One row per bookmark, in the same order. Coordinates that no longer fit `book` (a chapter or
    /// paragraph past the end, a negative index) still get a caption and get no preview.
    public static func rows(_ bookmarks: [Bookmark], in book: Book) -> [BookmarkRow] {
        bookmarks.map { row($0, in: book) }
    }

    private static func row(_ bookmark: Bookmark, in book: Book) -> BookmarkRow {
        let chapter = book.chapters.indices.contains(bookmark.chapterIndex)
            ? book.chapters[bookmark.chapterIndex] : nil
        let title = chapter.map { chapterTitle($0.title, index: bookmark.chapterIndex) }
            ?? "Chapter \(bookmark.chapterIndex + 1)"
        let preview: String
        if let chapter, chapter.paragraphs.indices.contains(bookmark.paragraphIndex) {
            // Kotlin `take(80).trim()`: the cut comes first.
            preview = chapter.paragraphs[bookmark.paragraphIndex].takeUTF16(80).kotlinTrim()
        } else {
            preview = ""
        }
        return BookmarkRow(
            id: bookmark.id,
            chapterIndex: bookmark.chapterIndex,
            paragraphIndex: bookmark.paragraphIndex,
            caption: "\(title) · ¶ \(bookmark.paragraphIndex + 1)",
            preview: preview
        )
    }
}

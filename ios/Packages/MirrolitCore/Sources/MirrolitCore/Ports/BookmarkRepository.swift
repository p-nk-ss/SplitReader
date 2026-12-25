import Foundation

/// Paragraph-level bookmarks within a book. A port of `BookmarkRepository.kt` without `toggle`
/// (the reader adds or removes, never toggles in the database), `listForBook` and
/// `replaceForBook` (the legacy migration, a spec non-goal).
public protocol BookmarkRepository: Sendable {
    /// The book's bookmarks ordered by chapter, then paragraph: the current list first, then every
    /// change (an equal list is not delivered again). Never ends by itself: a failed read is reported
    /// and observed again after a pause; it ends only when the iteration stops.
    func observeForBook(_ uri: String) -> AsyncStream<[Bookmark]>

    /// Adds a bookmark at (chapter, paragraph) unless one is already there: check and insert are
    /// one statement. Throws when the book has no row.
    func add(_ bookUri: String, chapterIndex: Int, paragraphIndex: Int) async throws

    /// Removes every bookmark at (chapter, paragraph); none there is not an error.
    func remove(_ bookUri: String, chapterIndex: Int, paragraphIndex: Int) async throws
}

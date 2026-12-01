import Foundation

/// The single way a book leaves the library. A port of `DeleteBookUseCase.kt`. Either way the book
/// is gone from every library list, stops counting toward the free-tier limit (adding it again
/// needs a free slot, like any new book) and its files in the container are removed: the book file,
/// cover and pictures (see `BookFiles`) -- they come back when the book is imported again.
///
/// What happens to the reader's own work in the book is their choice (`alsoReadingData`):
///  - kept (the dialog's default): Reading position, progress, excerpt, "finished", bookmarks and
///    notes stay stored, out of sight. The same file imported again opens where they stopped.
///  - deleted: the library row goes for good -- with it the bookmarks and notes -- and everything
///    remembered about the book is forgotten, so the same file added again is a new, unread book.
///
/// Never deleted: saved words, reading sessions and cached translations.
///
/// The row goes first: if that fails nothing else is touched and the book stays whole. Once it is
/// gone the rest runs to the end even if the caller is cancelled (Kotlin: `NonCancellable`) -- a
/// half-deleted book would leave exactly the stale progress and orphan files this use case exists
/// to remove.
public struct DeleteBookUseCase: Sendable {
    private let library: any BookLibraryRepository
    private let preferences: any ReadingPreferences
    private let files: any BookFiles

    public init(library: any BookLibraryRepository, preferences: any ReadingPreferences, files: any BookFiles) {
        self.library = library
        self.preferences = preferences
        self.files = files
    }

    public func delete(_ uri: String, alsoReadingData: Bool) async throws {
        // An unstructured task does not inherit the caller's cancellation, and awaiting its value
        // waits for the end even when the caller is cancelled.
        let library = library, preferences = preferences, files = files
        try await Task {
            if alsoReadingData {
                try await library.deleteBook(uri)
                preferences.forgetBook(uri)
            } else {
                try await library.removeBook(uri)
            }
            await files.deleteFor(uri) // best-effort: never throws
        }.value
    }
}

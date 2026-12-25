import Foundation

/// Stores the reader's library of opened books and their last-opened ordering. A port of
/// `BookLibraryRepository.kt` without the Same book moves: on iOS a book's uri is its content key,
/// so the same file is the same row by construction.
public protocol BookLibraryRepository: Sendable {
    /// The library, most recently opened first: the current value first, then every change (an equal
    /// list is not delivered again). Never ends by itself: a failed read is reported and observed again
    /// after a pause; it ends only when the iteration stops.
    func getAllBooks() -> AsyncStream<[LibraryBook]>

    /// The library as `getAllBooks` shows it now (the same rows in the same order), read once.
    /// Throws when the read fails.
    func allBooks() async throws -> [LibraryBook]

    /// Writes `book`'s row (an update in place), taking a Removed book back into the library. A
    /// stored cover is kept when `book` has none.
    func saveBook(_ book: Book) async throws

    func touchBook(_ uri: String) async throws

    /// Takes the book out of the library but keeps what the reader made in it: from now on it is
    /// absent from `getAllBooks`, `bookCount` and `exists`, while its bookmarks and notes stay
    /// stored and come back when the same book is saved again.
    func removeBook(_ uri: String) async throws

    /// Deletes the book for good, with its bookmarks and notes -- also one that was only removed.
    func deleteBook(_ uri: String) async throws

    /// Current number of books in the library -- used to enforce the free-tier limit.
    func bookCount() async throws -> Int

    /// Whether a book with `uri` is in the library (i.e. adding it is a re-open, not new).
    func exists(_ uri: String) async throws -> Bool

    /// The row for `uri`, in the library or removed; nil when the library never held it. The only
    /// read that also sees Removed books.
    func stored(_ uri: String) async throws -> StoredBook?
}

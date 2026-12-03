import Foundation
import MirrolitCore
import Testing
@testable import MirrolitData

/// A port of the repository cases of `RemovedBookTest.kt`. A removed book leaves the library and
/// frees its free-tier slot, but its bookmarks and notes wait for the same book to be saved again:
/// they hang off the book row (ON DELETE CASCADE), so the row stays, hidden.
///
/// Kotlin drives these through `DeleteBookUseCase` and `AddBookToLibraryUseCase`; here their
/// repository steps are called directly: a delete that keeps the reading data is `removeBook`, one
/// that deletes it is `deleteBook`, an add is `saveBook`. The cases that need the use cases'
/// preferences, files or free-tier gate are ported with the real pieces in Task 6.
struct RemovedBookTests {
    private let uri = String(repeating: "ab", count: 32)

    /// Kotlin's `setUp`: the book saved with a cover, a bookmark and a note.
    private func withStoredBook(_ body: (LibraryFixture) async throws -> Void) async throws {
        try await withTempDir { root in
            let f = try LibraryFixture(root: root)
            // The file exists: only the removal, not a missing file, may drop it on the way back.
            let cover = try f.makeFile("covers/old.jpg")
            try await f.library.saveBook(libraryBook(uri, cover: cover.path))
            try f.addBookmark(uri, chapter: 1, paragraph: 0)
            try f.addNote(uri, body: "mine")
            try await body(f)
        }
    }

    @Test("a deleted book is in no library list, count or owned check")
    func removedBookIsInNoRead() async throws {
        try await withStoredBook { f in
            try await f.library.removeBook(uri)

            #expect(await f.books().map(\.uri) == [])
            #expect(try await f.library.bookCount() == 0)
            #expect(try await f.library.exists(uri) == false)
            #expect(try await f.library.stored(uri) == StoredBook(uri: uri, contentKey: uri, removed: true))
        }
    }

    @Test("a book added again does not get back the cover file that was deleted with it")
    func noCoverFromBeforeTheRemoval() async throws {
        try await withStoredBook { f in
            try await f.library.removeBook(uri)

            // A re-parse that came back without a cover: "keep the stored one" must not resurrect a
            // path the removal's file step deletes.
            try await f.library.saveBook(libraryBook(uri, cover: nil))
            #expect(await f.books().map(\.coverPath) == [nil])

            let fresh = f.filesDir.appendingPathComponent("covers/new.jpg").path
            try await f.library.saveBook(libraryBook(uri, cover: fresh))
            #expect(await f.books().map(\.coverPath) == [fresh])
        }
    }

    @Test("a book added again takes the fresh title and moves to the top")
    func addedAgainMovesToTop() async throws {
        try await withStoredBook { f in
            let other = String(repeating: "cd", count: 32)
            try await f.library.saveBook(libraryBook(other))
            try await f.library.removeBook(uri)

            try await f.library.saveBook(libraryBook(uri, title: "Renamed"))

            let listed = await f.books()
            #expect(listed.map(\.uri) == [uri, other])
            #expect(listed.first?.title == "Renamed")
            #expect(try await f.library.stored(uri) == StoredBook(uri: uri, contentKey: uri, removed: false))
        }
    }

    @Test("saved words and reading sessions are never deleted")
    func wordsAndSessionsStay() async throws {
        try await withStoredBook { f in
            try f.addSavedWord(uri)
            try f.addReadingSession(uri)

            try await f.library.removeBook(uri)
            #expect(try f.column("SELECT word FROM saved_words") == ["w"])
            #expect(try f.column("SELECT durationSeconds FROM reading_sessions") == ["60"])

            try await f.library.saveBook(libraryBook(uri))
            try await f.library.deleteBook(uri)
            #expect(try f.column("SELECT word FROM saved_words") == ["w"])
            #expect(try f.column("SELECT durationSeconds FROM reading_sessions") == ["60"])
        }
    }

    @Test("a book deleted first without and then with its reading data leaves nothing behind")
    func removedThenDeletedLeavesNothing() async throws {
        try await withStoredBook { f in
            try await f.library.removeBook(uri)
            #expect(try f.column("SELECT uri FROM books") == [uri])

            try await f.library.saveBook(libraryBook(uri))
            try await f.library.deleteBook(uri)

            #expect(try f.column("SELECT uri FROM books") == [])
            #expect(try f.column("SELECT bookUri FROM bookmarks") == [])
            #expect(try await f.library.stored(uri) == nil)
        }
    }

    @Test("opening a removed book's row by a stale touch does not bring it back")
    func staleTouchKeepsItRemoved() async throws {
        try await withStoredBook { f in
            try await f.library.removeBook(uri)
            try await f.library.touchBook(uri)
            #expect(await f.books().map(\.uri) == [])
            #expect(try await f.library.exists(uri) == false)
            #expect(try await f.library.bookCount() == 0)
        }
    }
}

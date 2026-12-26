import Foundation
import GRDB
import MirrolitCore
import MirrolitCoreTestSupport
import Testing
@testable import MirrolitData

/// The SQL statements the database's writer connection ran, in order (`Database.trace`).
final class StatementLog: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []

    /// Installs the log on `database`'s writer connection.
    init(_ database: AppDatabase) {
        database.writer.writeWithoutTransaction { db in
            db.trace(options: .statement) { [weak self] event in
                guard case .statement(let statement) = event else { return }
                self?.lock.withLock { self?.recorded.append(statement.sql) }
            }
        }
    }

    var statements: [String] { lock.withLock { recorded } }
}

/// A port of `BookLibraryRepositoryResaveTest.kt` and `BookMapperTest.kt`, and the iOS rules: the
/// cover is stored relative to the files folder, `getAllBooks` is a live observation.
///
/// Saving a book that is already in the library (re-import of the same file) must update its row in
/// place. Every child table references `books.uri`: bookmarks and notes with ON DELETE CASCADE,
/// saved words and reading sessions with ON DELETE SET NULL. A save that deletes and re-inserts the
/// row (SQLite `INSERT OR REPLACE`) fires those actions and silently wipes or orphans the reader's
/// data. A real GRDB database, so the production foreign keys and statements are what run.
struct BookLibraryRepositoryTests {
    private let uri = String(repeating: "ab", count: 32)

    /// Kotlin's `setUp`: the book saved, with a bookmark, a saved word and a reading session.
    private func withSavedBook(
        on storage: Storage = .inMemory, _ body: (LibraryFixture) async throws -> Void
    ) async throws {
        try await withTempDir { root in
            let fixture = try LibraryFixture(root: root, database: storage.open(in: root))
            try await fixture.library.saveBook(libraryBook(uri))
            try fixture.addBookmark(uri)
            try fixture.addSavedWord(uri)
            try fixture.addReadingSession(uri)
            try await body(fixture)
        }
    }

    // MARK: BookLibraryRepositoryResaveTest

    @Test("re-saving a book keeps its bookmarks")
    func resaveKeepsBookmarks() async throws {
        try await withSavedBook { f in
            try await f.library.saveBook(libraryBook(uri))
            #expect(try f.column("SELECT bookUri FROM bookmarks") == [uri])
        }
    }

    @Test("re-saving a book keeps saved words and reading sessions attached to it")
    func resaveKeepsWordsAndSessions() async throws {
        try await withSavedBook { f in
            try await f.library.saveBook(libraryBook(uri))
            #expect(try f.column("SELECT bookUri FROM saved_words") == [uri])
            #expect(try f.column("SELECT bookUri FROM reading_sessions") == [uri])
        }
    }

    @Test("deleting a book deletes its bookmarks and keeps its saved words and reading history, detached")
    func deleteDetachesWordsAndSessions() async throws {
        try await withSavedBook { f in
            try await f.library.deleteBook(uri)
            #expect(try f.column("SELECT bookUri FROM bookmarks") == [])
            #expect(try f.column("SELECT bookUri FROM saved_words") == [nil])
            #expect(try f.column("SELECT bookUri FROM reading_sessions") == [nil])
        }
    }

    @Test("re-saving a book still updates its metadata")
    func resaveUpdatesMetadata() async throws {
        try await withSavedBook { f in
            try await f.library.saveBook(libraryBook(uri, title: "Renamed", chapters: 5))
            let saved = await f.books()
            #expect(saved.map(\.title) == ["Renamed"])
            #expect(saved.map(\.chapterCount) == [5])
        }
    }

    @Test("re-saving a book with no cover keeps the stored cover while its file is there")
    func resaveKeepsStoredCover() async throws {
        try await withSavedBook { f in
            let cover = try f.makeFile("covers/x.jpg")
            try await f.library.saveBook(libraryBook(uri, cover: cover.path))
            try await f.library.saveBook(libraryBook(uri, cover: nil))
            #expect(await f.books().map(\.coverPath) == [cover.path])
        }
    }

    /// A stored path whose file is gone (deleted, storage cleared) is a card with a broken cover for good.
    @Test("re-saving a book with no cover drops a stored cover whose file is gone")
    func resaveDropsDeadCover() async throws {
        try await withSavedBook { f in
            let cover = try f.makeFile("covers/x.jpg")
            try await f.library.saveBook(libraryBook(uri, cover: cover.path))
            try FileManager.default.removeItem(at: cover)
            try await f.library.saveBook(libraryBook(uri, cover: nil))
            #expect(await f.books().map(\.coverPath) == [nil])
        }
    }

    @Test("re-saving a book with a new cover replaces the stored cover")
    func resaveReplacesCover() async throws {
        try await withSavedBook { f in
            let x = f.filesDir.appendingPathComponent("covers/x.jpg").path
            let y = f.filesDir.appendingPathComponent("covers/y.jpg").path
            try await f.library.saveBook(libraryBook(uri, cover: x))
            try await f.library.saveBook(libraryBook(uri, cover: y))
            #expect(await f.books().map(\.coverPath) == [y])
        }
    }

    /// The stored cover is read and the row written in ONE write transaction. As two, a removal
    /// could land between them -- and the save then brought the book back with the cover path of
    /// the file that removal deleted. Kotlin pins it with a DAO whose cover read removes the book;
    /// GRDB serialises writes, so here the trace pins that nothing ends the transaction between
    /// the read and the write.
    @Test("a removal can not land between reading the stored cover and saving the book",
          arguments: Storage.allCases)
    func coverReadAndSaveAreOneTransaction(storage: Storage) async throws {
        try await withSavedBook(on: storage) { f in
            let cover = try f.makeFile("covers/x.jpg")
            try await f.library.saveBook(libraryBook(uri, cover: cover.path))
            let log = StatementLog(f.database)

            try await f.library.saveBook(libraryBook(uri, cover: nil))

            let statements = log.statements
            let read = statements.firstIndex { $0.contains("SELECT coverPath FROM books") }
            let write = statements.firstIndex { $0.contains("INSERT INTO books") }
            try #require(read != nil && write != nil, "\(statements)")
            #expect(read! < write!, "\(statements)")
            let begin = statements[..<read!].lastIndex { $0.hasPrefix("BEGIN") }
            let end = statements[..<read!].lastIndex { $0.hasPrefix("COMMIT") || $0.hasPrefix("ROLLBACK") }
            #expect(begin != nil && (end == nil || end! < begin!), "no transaction open at the read: \(statements)")
            let between = statements[read!..<write!]
            #expect(!between.contains { $0.hasPrefix("COMMIT") || $0.hasPrefix("ROLLBACK") || $0.hasPrefix("BEGIN") },
                    "the transaction ended between the read and the write: \(statements)")
        }
    }

    // MARK: BookMapperTest

    @Test("toDomain_copiesEveryField")
    func mapperCopiesEveryField() {
        let filesDir = URL(fileURLWithPath: "/container/files", isDirectory: true)
        let e = BookRecord(
            uri: "uri://x", title: "Title", author: "Author", coverPath: "cover/p", lastOpenedAt: 123,
            chapterCount: 7, synopsis: "syn", removedAt: nil, contentKey: "uri://x")
        let d = e.toDomain(filesDir: filesDir)
        #expect(d.uri == e.uri)
        #expect(d.title == e.title)
        #expect(d.author == e.author)
        // Stored relative, read absolute: resolved against the current files folder.
        #expect(d.coverPath == "/container/files/cover/p")
        #expect(d.lastOpenedAt == e.lastOpenedAt)
        #expect(d.chapterCount == e.chapterCount)
        #expect(d.synopsis == e.synopsis)

        var noCover = e
        noCover.coverPath = nil
        #expect(noCover.toDomain(filesDir: filesDir).coverPath == nil)
    }

    // MARK: iOS rules

    @Test("the cover path is stored relative to the files folder")
    func coverStoredRelative() async throws {
        try await withTempDir { root in
            let f = try LibraryFixture(root: root)
            let cover = f.filesDir.appendingPathComponent("covers/\(uri).jpg")
            try await f.library.saveBook(libraryBook(uri, cover: cover.path))
            #expect(try f.column("SELECT coverPath FROM books") == ["covers/\(uri).jpg"])
            #expect(await f.books().map(\.coverPath) == [cover.path])
        }
    }

    @Test("a library re-opened over a moved files folder returns covers under the new folder")
    func coverFollowsMovedFilesFolder() async throws {
        try await withTempDir { root in
            let path = root.appendingPathComponent("db/mirrolit.sqlite")
            do {
                let before = try LibraryFixture(
                    root: root, database: AppDatabase(path: path),
                    filesDir: root.appendingPathComponent("old/files", isDirectory: true))
                let cover = try before.makeFile("covers/x.jpg")
                try await before.library.saveBook(libraryBook(uri, cover: cover.path))
            }
            // The container moved (reinstall, restore): same database, new files folder.
            let after = try LibraryFixture(
                root: root, database: AppDatabase(path: path),
                filesDir: root.appendingPathComponent("new/files", isDirectory: true))
            #expect(await after.books().map(\.coverPath) == [after.filesDir.appendingPathComponent("covers/x.jpg").path])
        }
    }

    @Test("a cover outside the files folder is not stored", arguments: [
        "outside/covers/x.jpg", // a sibling folder
        "filesX/covers/x.jpg", // a sibling whose name starts like the files folder
        "files/../outside/x.jpg", // under it by text only
        "files", // the folder itself
    ])
    func coverOutsideFilesNotStored(relativeToRoot: String) async throws {
        try await withTempDir { root in
            let f = try LibraryFixture(root: root)
            let cover = root.path + "/" + relativeToRoot
            try await f.library.saveBook(libraryBook(uri, cover: cover))
            #expect(try f.column("SELECT coverPath FROM books") == [nil])
            #expect(await f.books().map(\.coverPath) == [nil])
        }
    }

    /// "Not under filesDir" means "no cover given": the stored one is kept, as for a book without one.
    @Test("a cover outside the files folder keeps the stored cover")
    func coverOutsideFilesKeepsStored() async throws {
        try await withTempDir { root in
            let f = try LibraryFixture(root: root)
            let stored = try f.makeFile("covers/x.jpg")
            try await f.library.saveBook(libraryBook(uri, cover: stored.path))
            try await f.library.saveBook(libraryBook(uri, cover: root.appendingPathComponent("outside/y.jpg").path))
            #expect(try f.column("SELECT coverPath FROM books") == ["covers/x.jpg"])
        }
    }

    /// `/var/…` and `/private/var/…` (or any symlink) spell one folder: the cover is under it.
    @Test("a cover reached through a symlink of the files folder is stored relative",
          arguments: [true, false])
    func coverThroughSymlink(repositoryUsesLink: Bool) async throws {
        try await withTempDir { root in
            let real = root.appendingPathComponent("real", isDirectory: true)
            let link = root.appendingPathComponent("link", isDirectory: true)
            try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
            let repositorySide = (repositoryUsesLink ? link : real).appendingPathComponent("files", isDirectory: true)
            let coverSide = (repositoryUsesLink ? real : link).appendingPathComponent("files", isDirectory: true)
            let f = try LibraryFixture(root: root, filesDir: repositorySide)
            let cover = coverSide.appendingPathComponent("covers/x.jpg")
            try f.makeFile("covers/x.jpg")

            try await f.library.saveBook(libraryBook(uri, cover: cover.path))

            #expect(try f.column("SELECT coverPath FROM books") == ["covers/x.jpg"])
            #expect(await f.books().map(\.coverPath) == [repositorySide.appendingPathComponent("covers/x.jpg").path])
        }
    }

    @Test("lastOpenedAt is the current time in milliseconds on the default clock")
    func defaultClockIsMilliseconds() async throws {
        try await withTempDir { root in
            let f = try LibraryFixture(root: root, systemClock: true)
            let before = Int64(Date().timeIntervalSince1970 * 1000)
            try await f.library.saveBook(libraryBook(uri))
            let after = Int64(Date().timeIntervalSince1970 * 1000)
            let saved = try #require(await f.books().first?.lastOpenedAt)
            #expect(saved >= before - 1 && saved <= after + 1, "\(before) ≤ \(saved) ≤ \(after)")
        }
    }

    @Test("a failed library read is reported once, pauses 2 s, and the healed library is observed again",
          arguments: Storage.allCases)
    func failedReadObservesAgain(storage: Storage) async throws {
        try await withTempDir { root in
            let crashes = FakeCrashReporter()
            let pauses = PauseRecorder()
            let f = try LibraryFixture(
                root: root, database: storage.open(in: root), crashReporter: crashes, pauses: pauses)
            let other = String(repeating: "cd", count: 32)
            try await f.library.saveBook(libraryBook(uri))
            let collector = StreamCollector(f.library.getAllBooks())
            defer { collector.stop() }
            await collector.waitFor(count: 1)

            try await setTableAside("books", in: f.database)

            await waitUntil { pauses.requested.count == 1 }
            #expect(pauses.requested == [.seconds(2)])
            #expect(!collector.finished)
            #expect(crashes.calls.count == 1)
            #expect(crashes.calls.first?.message == "Library read failed")
            #expect(crashes.calls.first?.error is DatabaseError)

            try await restoreTable("books", in: f.database)
            pauses.release()
            try await f.library.saveBook(libraryBook(other))
            await collector.waitFor(count: 2)

            #expect(collector.values.map { $0.map(\.uri) } == [[uri], [other, uri]])
            #expect(crashes.calls.count == 1)
        }
    }

    /// The read count on the in-memory queue (`reads`): a save before the stop re-reads, one after it
    /// does not.
    @Test("the library stream ends when its consumer stops, and its observation with it")
    func endsWhenConsumerStops() async throws {
        try await withTempDir { root in
            let f = try LibraryFixture(root: root)
            let log = StatementLog(f.database)
            let query = "SELECT * FROM books WHERE removedAt IS NULL"
            let collector = StreamCollector(f.library.getAllBooks())
            defer { collector.stop() }
            await collector.waitFor(count: 1)
            try await f.library.saveBook(libraryBook(uri))
            await collector.waitFor(count: 2)

            collector.stop()
            await collector.waitForEnd()
            let before = reads(log, query)
            try await f.library.saveBook(libraryBook(String(repeating: "cd", count: 32)))

            #expect(before >= 2)
            #expect(reads(log, query) == before)
        }
    }

    @Test("a write that leaves the library list unchanged delivers nothing", arguments: Storage.allCases)
    func equalListIsNotDeliveredAgain(storage: Storage) async throws {
        try await withTempDir { root in
            let f = try LibraryFixture(root: root, database: storage.open(in: root))
            let other = String(repeating: "cd", count: 32)
            try await f.library.saveBook(libraryBook(uri))
            let collector = StreamCollector(f.library.getAllBooks())
            defer { collector.stop() }
            await collector.waitFor(count: 1)

            try await f.database.writer.write { db in try db.execute(sql: "UPDATE books SET title = title") }
            try await f.library.saveBook(libraryBook(other))
            await collector.waitFor(count: 2)

            #expect(collector.values.map { $0.map(\.uri) } == [[uri], [other, uri]])
        }
    }

    @Test("getAllBooks emits the current list first and again after a save, a touch and a removal",
          arguments: Storage.allCases)
    func getAllBooksIsLive(storage: Storage) async throws {
        try await withTempDir { root in
            let f = try LibraryFixture(root: root, database: storage.open(in: root))
            let other = String(repeating: "cd", count: 32)
            try await f.library.saveBook(libraryBook(uri, title: "First"))

            let collector = StreamCollector(f.library.getAllBooks())
            defer { collector.stop() }
            await collector.waitFor(count: 1)
            #expect(collector.values.map { $0.map(\.uri) } == [[uri]])

            try await f.library.saveBook(libraryBook(other))
            await collector.waitFor(count: 2)
            #expect(collector.values.last?.map(\.uri) == [other, uri])

            try await f.library.touchBook(uri)
            await collector.waitFor(count: 3)
            #expect(collector.values.last?.map(\.uri) == [uri, other])

            try await f.library.removeBook(other)
            await collector.waitFor(count: 4)
            #expect(collector.values.last?.map(\.uri) == [uri])
            #expect(collector.values.count == 4)
        }
    }

    /// The startup sweep reads the library once with `allBooks`: it must see exactly what the stream
    /// shows (a Removed book left out, most recently opened first, the cover resolved), and a failed
    /// read must throw rather than wait.
    @Test("allBooks reads once what getAllBooks shows, and throws when the read fails", arguments: Storage.allCases)
    func allBooksIsTheStreamsList(storage: Storage) async throws {
        try await withTempDir { root in
            let f = try LibraryFixture(root: root, database: storage.open(in: root))
            let other = String(repeating: "cd", count: 32), removed = String(repeating: "ef", count: 32)
            let cover = try f.makeFile("covers/x.jpg")
            try await f.library.saveBook(libraryBook(uri, cover: cover.path))
            try await f.library.saveBook(libraryBook(other))
            try await f.library.saveBook(libraryBook(removed))
            try await f.library.touchBook(uri)
            try await f.library.removeBook(removed)

            let once = try await f.library.allBooks()
            #expect(once.map(\.uri) == [uri, other])
            #expect(once.first?.coverPath == cover.path)
            #expect(once == (await f.books()))

            try await setTableAside("books", in: f.database)
            await #expect(throws: DatabaseError.self) { try await f.library.allBooks() }
        }
    }

    @Test("saving never replaces the row")
    func savingNeverReplaces() async throws {
        try await withTempDir { root in
            let f = try LibraryFixture(root: root)
            try await f.library.saveBook(libraryBook(uri))
            try f.addBookmark(uri)
            let log = StatementLog(f.database)

            for i in 0..<100 { try await f.library.saveBook(libraryBook(uri, title: "T\(i)")) }

            #expect(try f.column("SELECT bookUri FROM bookmarks") == [uri])
            let statements = log.statements
            #expect(statements.contains { $0.contains("INSERT INTO books") }, "the trace saw no save")
            let replacing = statements.filter {
                $0.uppercased().contains("DELETE FROM BOOKS") || $0.uppercased().contains("REPLACE")
            }
            #expect(replacing == [])
        }
    }
}

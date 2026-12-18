import Foundation
import GRDB
import MirrolitCore
import Testing
@testable import MirrolitData

/// A port of `BookmarkMapperTest.kt` and `BookmarkRepositoryReplaceTest.kt`'s ordering test, and the
/// iOS rules: an add that does nothing when a bookmark is already there (one statement), a remove
/// that takes every row at the coordinates, a live observation, and the book's row changing under
/// the bookmarks (Removed, deleted, never there). A real GRDB database with the production schema.
struct BookmarkRepositoryTests {
    private let uri = String(repeating: "ab", count: 32)
    private let other = String(repeating: "cd", count: 32)

    /// A library and a bookmark repository on one database, the book `uri` saved. The repository's
    /// clock ticks from 5_000 (its first add is 5_001).
    private func withBook(
        on storage: Storage, crashReporter: any CrashReporter = .none,
        _ body: (LibraryFixture, BookmarkRepositoryImpl) async throws -> Void
    ) async throws {
        try await withTempDir { root in
            let fixture = try LibraryFixture(root: root, database: storage.open(in: root))
            try await fixture.library.saveBook(libraryBook(uri))
            let clock = TickingClock(start: 5_000)
            let repository = BookmarkRepositoryImpl(
                database: fixture.database, crashReporter: crashReporter, now: { clock.now() })
            try await body(fixture, repository)
        }
    }

    /// Every bookmark row, in id order.
    private func rows(_ f: LibraryFixture) throws -> [BookmarkRecord] {
        try f.database.writer.read { db in
            try BookmarkRecord.fetchAll(db, sql: "SELECT * FROM bookmarks ORDER BY id")
        }
    }

    /// `observeForBook`'s first value: the bookmarks now. Bounded.
    private func current(
        _ repository: BookmarkRepositoryImpl, _ bookUri: String,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async -> [Bookmark] {
        let collector = StreamCollector(repository.observeForBook(bookUri))
        defer { collector.stop() }
        await collector.waitFor(count: 1, sourceLocation: sourceLocation)
        return collector.values.first ?? []
    }

    private func coordinates(_ list: [Bookmark]) -> [[Int]] {
        list.map { [$0.chapterIndex, $0.paragraphIndex] }
    }

    // MARK: BookmarkMapperTest

    @Test("toDomain_copiesEveryField")
    func toDomainCopiesEveryField() {
        let e = BookmarkRecord(id: 5, bookUri: "u", chapterIndex: 2, paragraphIndex: 9, label: "lbl", createdAt: 111)
        let d = e.toDomain()
        #expect(d.id == e.id)
        #expect(d.bookUri == e.bookUri)
        #expect(d.chapterIndex == e.chapterIndex)
        #expect(d.paragraphIndex == e.paragraphIndex)
        #expect(d.label == e.label)
        #expect(d.createdAt == e.createdAt)
    }

    // MARK: BookmarkRepositoryReplaceTest

    @Test("observeForBook orders by chapter then paragraph", arguments: Storage.allCases)
    func observeOrdersByChapterThenParagraph(storage: Storage) async throws {
        try await withBook(on: storage) { _, repo in
            try await repo.add(uri, chapterIndex: 1, paragraphIndex: 0)
            try await repo.add(uri, chapterIndex: 0, paragraphIndex: 7)
            try await repo.add(uri, chapterIndex: 0, paragraphIndex: 2)
            #expect(coordinates(await current(repo, uri)) == [[0, 2], [0, 7], [1, 0]])
        }
    }

    // MARK: add

    @Test("adding twice at one paragraph keeps one row, made by the first add", arguments: Storage.allCases)
    func addTwiceKeepsOneRow(storage: Storage) async throws {
        try await withBook(on: storage) { f, repo in
            try await repo.add(uri, chapterIndex: 0, paragraphIndex: 3)
            try await repo.add(uri, chapterIndex: 0, paragraphIndex: 3)
            let all = try rows(f)
            #expect(all.count == 1)
            #expect(all.first?.createdAt == 5_001)
            #expect(all.first?.label == nil)
            #expect(all.first.map { [$0.chapterIndex, $0.paragraphIndex] } == [0, 3])
        }
    }

    /// Review Focus 3: the check and the insert are one statement, so racing adds cannot both insert.
    @Test("20 concurrent adds at one paragraph leave exactly one row")
    func concurrentAddsLeaveOneRow() async throws {
        try await withBook(on: .file) { f, repo in
            try await withThrowingTaskGroup(of: Void.self) { group in
                for _ in 0..<20 {
                    group.addTask { try await repo.add(self.uri, chapterIndex: 0, paragraphIndex: 3) }
                }
                try await group.waitForAll()
            }
            #expect(try rows(f).count == 1)
        }
    }

    // MARK: remove

    @Test("remove deletes every row at the coordinates", arguments: Storage.allCases)
    func removeDeletesEveryRow(storage: Storage) async throws {
        try await withBook(on: storage) { f, repo in
            try f.addBookmark(uri, chapter: 1, paragraph: 4)
            try f.addBookmark(uri, chapter: 1, paragraph: 4)
            try #require(try rows(f).count == 2)
            try await repo.remove(uri, chapterIndex: 1, paragraphIndex: 4)
            #expect(try rows(f).isEmpty)
        }
    }

    @Test("removing where there is no bookmark does not throw", arguments: Storage.allCases)
    func removeNothingDoesNotThrow(storage: Storage) async throws {
        try await withBook(on: storage) { f, repo in
            await #expect(throws: Never.self) {
                try await repo.remove(uri, chapterIndex: 3, paragraphIndex: 3)
            }
            let remaining = try rows(f)
            #expect(remaining.isEmpty)
        }
    }

    @Test("remove leaves another book's bookmark at the same coordinates", arguments: Storage.allCases)
    func removeLeavesOtherBook(storage: Storage) async throws {
        try await withBook(on: storage) { f, repo in
            try await f.library.saveBook(libraryBook(other))
            try await repo.add(uri, chapterIndex: 0, paragraphIndex: 1)
            try await repo.add(other, chapterIndex: 0, paragraphIndex: 1)
            try await repo.remove(uri, chapterIndex: 0, paragraphIndex: 1)
            #expect(try rows(f).map(\.bookUri) == [other])
        }
    }

    // MARK: the stream

    @Test("observeForBook gives the current list first, then a new list after an add and after a remove",
          arguments: Storage.allCases)
    func observeIsLive(storage: Storage) async throws {
        try await withBook(on: storage) { f, repo in
            try f.addBookmark(uri, chapter: 0, paragraph: 5)
            try f.addBookmark(uri, chapter: 1, paragraph: 0)
            let collector = StreamCollector(repo.observeForBook(uri))
            defer { collector.stop() }

            await collector.waitFor(count: 1)
            #expect(collector.values.map(coordinates) == [[[0, 5], [1, 0]]])

            try await repo.add(uri, chapterIndex: 0, paragraphIndex: 9)
            await collector.waitFor(count: 2)
            #expect(collector.values.last.map(coordinates) == [[0, 5], [0, 9], [1, 0]])
            #expect(collector.values.last?.first { $0.paragraphIndex == 9 }?.createdAt == 5_001)

            // Another book's bookmark changes the table but not this list, so it delivers nothing.
            try await f.library.saveBook(libraryBook(other))
            try await repo.add(other, chapterIndex: 0, paragraphIndex: 9)
            try await repo.remove(uri, chapterIndex: 0, paragraphIndex: 5)
            await collector.waitFor(count: 3)
            #expect(collector.values.last.map(coordinates) == [[0, 9], [1, 0]])
            #expect(collector.values.count == 3)
        }
    }

    /// Stopping the collector cancels the observation: after it, a read that would fail is never
    /// made. Proved on the in-memory queue, where a live observation re-reads inside the write that
    /// changed the table and so queues its report before the second observation even starts; the
    /// second observation's report is the event the test waits for.
    @Test("the stream ends when its collector stops, and the observation with it")
    func endsWhenCollectorStops() async throws {
        let crashes = FakeCrashReporter()
        try await withBook(on: .inMemory, crashReporter: crashes) { f, repo in
            try f.addBookmark(uri)
            let first = StreamCollector(repo.observeForBook(uri))
            await first.waitFor(count: 1)
            first.stop()
            await first.waitForEnd()
            #expect(crashes.calls.isEmpty)

            // A live observation of the first stream would now fail its re-read and report.
            try await breakBookmarksTable(f)
            let second = StreamCollector(repo.observeForBook(uri))
            defer { second.stop() }
            await second.waitForEnd()

            #expect(crashes.calls.count == 1)
        }
    }

    @Test("a failed read is reported once and ends the stream", arguments: Storage.allCases)
    func failedReadIsReported(storage: Storage) async throws {
        let crashes = FakeCrashReporter()
        try await withBook(on: storage, crashReporter: crashes) { f, repo in
            let collector = StreamCollector(repo.observeForBook(uri))
            defer { collector.stop() }
            await collector.waitFor(count: 1)

            try await breakBookmarksTable(f)

            await collector.waitForEnd()
            #expect(collector.values.count == 1)
            #expect(crashes.calls.count == 1)
            #expect(crashes.calls.first?.message == "Bookmarks read failed")
            // A `DatabaseError` because `breakBookmarksTable` leaves a table the query cannot read.
            #expect(crashes.calls.first?.error is DatabaseError)
        }
    }

    /// The query no longer runs: `bookmarks` comes back without its columns.
    private func breakBookmarksTable(_ f: LibraryFixture) async throws {
        try await f.database.writer.write { db in
            try db.execute(sql: "DROP TABLE bookmarks")
            try db.execute(sql: "CREATE TABLE bookmarks (bookUri TEXT NOT NULL)")
            try db.execute(sql: "INSERT INTO bookmarks (bookUri) VALUES (?)", arguments: [uri])
        }
    }

    /// A real observation cannot be made to fail with `CancellationError`, so the handler every
    /// observation error goes through is called directly.
    @Test("a cancelled bookmarks read is not reported, and ends the stream")
    func cancelledReadIsNotReported() async {
        let crashes = FakeCrashReporter()
        let (stream, continuation) = AsyncStream.makeStream(of: [Bookmark].self)
        let collector = StreamCollector(stream)
        defer { collector.stop() }

        BookmarkRepositoryImpl.readFailed(CancellationError(), crashReporter: crashes, continuation: continuation)

        await collector.waitForEnd()
        #expect(crashes.calls.isEmpty)
    }

    @Test("any other read error is reported once as \"Bookmarks read failed\", and ends the stream")
    func otherReadErrorIsReported() async {
        struct Broken: Error {}
        let crashes = FakeCrashReporter()
        let (stream, continuation) = AsyncStream.makeStream(of: [Bookmark].self)
        let collector = StreamCollector(stream)
        defer { collector.stop() }

        BookmarkRepositoryImpl.readFailed(Broken(), crashReporter: crashes, continuation: continuation)

        await collector.waitForEnd()
        #expect(crashes.calls.count == 1)
        #expect(crashes.calls.first?.message == "Bookmarks read failed")
        #expect(crashes.calls.first?.error is Broken)
    }

    // MARK: Review Focus 1: the book under the bookmarks changes

    @Test("a Removed book keeps its bookmarks, and a save brings them back with the same ids",
          arguments: Storage.allCases)
    func removedBookKeepsBookmarks(storage: Storage) async throws {
        try await withBook(on: storage) { f, repo in
            try await repo.add(uri, chapterIndex: 0, paragraphIndex: 1)
            try await repo.add(uri, chapterIndex: 1, paragraphIndex: 0)
            let before = await current(repo, uri)
            try #require(before.count == 2)

            try await f.library.removeBook(uri)
            #expect(await current(repo, uri) == before)

            try await f.library.saveBook(libraryBook(uri))
            let after = await current(repo, uri)
            #expect(after == before)
            #expect(after.map(\.id) == before.map(\.id))
        }
    }

    @Test("deleting the book empties the list, and a new save starts with no bookmarks",
          arguments: Storage.allCases)
    func deletedBookLosesBookmarks(storage: Storage) async throws {
        try await withBook(on: storage) { f, repo in
            try await repo.add(uri, chapterIndex: 0, paragraphIndex: 1)
            try await repo.add(uri, chapterIndex: 1, paragraphIndex: 0)
            let collector = StreamCollector(repo.observeForBook(uri))
            defer { collector.stop() }
            await collector.waitFor(count: 1)
            try #require(collector.values.first?.count == 2)

            try await f.library.deleteBook(uri)
            await collector.waitFor(count: 2)
            #expect(collector.values.last == [])

            // A save changes no bookmark, so nothing arrives; the add after it is what is awaited.
            try await f.library.saveBook(libraryBook(uri))
            try await repo.add(uri, chapterIndex: 0, paragraphIndex: 4)
            await collector.waitFor(count: 3)
            #expect(collector.values.last.map(coordinates) == [[0, 4]])
        }
    }

    @Test("an add for a uri without a book row throws and writes nothing", arguments: Storage.allCases)
    func addWithoutBookThrows(storage: Storage) async throws {
        try await withBook(on: storage) { f, repo in
            let error = await #expect(throws: DatabaseError.self) {
                try await repo.add(other, chapterIndex: 0, paragraphIndex: 0)
            }
            #expect(error?.extendedResultCode == .SQLITE_CONSTRAINT_FOREIGNKEY, "\(String(describing: error))")
            let remaining = try rows(f)
            #expect(remaining.isEmpty)
        }
    }

    // MARK: Review Focus 5: many bookmarks

    @Test("1,000 bookmarks written in reverse arrive in chapter and paragraph order", arguments: Storage.allCases)
    func thousandBookmarksInOrder(storage: Storage) async throws {
        try await withBook(on: storage) { f, repo in
            try await f.database.writer.write { db in
                for chapter in (0..<10).reversed() {
                    for paragraph in (0..<100).reversed() {
                        try db.execute(
                            sql: "INSERT INTO bookmarks (bookUri, chapterIndex, paragraphIndex, createdAt) VALUES (?, ?, ?, 1)",
                            arguments: [uri, chapter, paragraph])
                    }
                }
            }
            let list = await current(repo, uri)
            let expected = (0..<10).flatMap { chapter in (0..<100).map { [chapter, $0] } }
            #expect(list.count == 1_000)
            #expect(coordinates(list) == expected)
        }
    }
}

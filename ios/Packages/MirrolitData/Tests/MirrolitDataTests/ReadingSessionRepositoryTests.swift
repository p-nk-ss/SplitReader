import Foundation
import GRDB
import MirrolitCore
import MirrolitCoreTestSupport
import Testing
@testable import MirrolitData

/// A port of `ReadingSessionMapperTest.kt` and the iOS rules of `ReadingSessionRepositoryImpl`: one
/// insert (a vanished book row gives a NULL `bookUri`, Plan 4D "Differs from Android" 4) and one observed
/// query of the sessions since a bound (Differs 1), with Review Focus 4 (the book's row changing under
/// the sessions, concurrency, volume). A real GRDB database with the production schema.
struct ReadingSessionRepositoryTests {
    private let uri = String(repeating: "ab", count: 32)

    /// A library and a session repository on one database, the book `uri` saved.
    private func withRepository(
        on storage: Storage, crashReporter: any CrashReporter = .none, pauses: PauseRecorder = PauseRecorder(),
        _ body: (LibraryFixture, ReadingSessionRepositoryImpl) async throws -> Void
    ) async throws {
        try await withTempDir { root in
            let fixture = try LibraryFixture(root: root, database: storage.open(in: root))
            try await fixture.library.saveBook(libraryBook(uri, title: "Book"))
            let repository = ReadingSessionRepositoryImpl(
                database: fixture.database, crashReporter: crashReporter, pause: { try await pauses.pause($0) })
            try await body(fixture, repository)
        }
    }

    private func session(
        id: Int64 = 0, bookUri: String?, title: String = "Book", lang: String = "en", startedAt: Int64 = 100,
        endedAt: Int64 = 200, duration: Int = 100, paragraphs: Int = 4
    ) -> ReadingSession {
        ReadingSession(
            id: id, bookUri: bookUri, bookTitle: title, sourceLang: lang, startedAt: startedAt, endedAt: endedAt,
            durationSeconds: duration, paragraphsRead: paragraphs)
    }

    /// A stream's first value: the list now. Bounded.
    private func current(
        _ stream: AsyncStream<[ReadingSession]>, sourceLocation: SourceLocation = #_sourceLocation
    ) async -> [ReadingSession] {
        let collector = StreamCollector(stream)
        defer { collector.stop() }
        await collector.waitFor(count: 1, sourceLocation: sourceLocation)
        return collector.values.first ?? []
    }

    // MARK: ReadingSessionMapperTest

    @Test("session_roundTrip_preservesEveryField: toDomain copies every field")
    func toDomainCopiesEveryField() {
        let e = ReadingSessionRecord(
            id: 7, bookUri: "u", bookTitle: "bt", sourceLang: "en", startedAt: 100, endedAt: 200,
            durationSeconds: 100, paragraphsRead: 4)
        let d = e.toDomain()
        #expect(d.id == e.id)
        #expect(d.bookUri == e.bookUri)
        #expect(d.bookTitle == e.bookTitle)
        #expect(d.sourceLang == e.sourceLang)
        #expect(d.startedAt == e.startedAt)
        #expect(d.endedAt == e.endedAt)
        #expect(d.durationSeconds == e.durationSeconds)
        #expect(d.paragraphsRead == e.paragraphsRead)
    }

    // MARK: record

    @Test("record writes one row with every column as given", arguments: Storage.allCases)
    func recordWritesEveryColumn(storage: Storage) async throws {
        try await withRepository(on: storage) { f, repo in
            try await repo.record(session(
                bookUri: uri, title: "bt", lang: "de", startedAt: 1_000, endedAt: 61_000, duration: 60,
                paragraphs: 9))
            #expect(try f.column("SELECT COUNT(*) FROM reading_sessions") == ["1"])
            #expect(try f.column("SELECT bookUri FROM reading_sessions") == [uri])
            #expect(try f.column("SELECT bookTitle FROM reading_sessions") == ["bt"])
            #expect(try f.column("SELECT sourceLang FROM reading_sessions") == ["de"])
            #expect(try f.column("SELECT startedAt FROM reading_sessions") == ["1000"])
            #expect(try f.column("SELECT endedAt FROM reading_sessions") == ["61000"])
            #expect(try f.column("SELECT durationSeconds FROM reading_sessions") == ["60"])
            #expect(try f.column("SELECT paragraphsRead FROM reading_sessions") == ["9"])
        }
    }

    @Test("record ignores the session's id", arguments: Storage.allCases)
    func recordIgnoresId(storage: Storage) async throws {
        try await withRepository(on: storage) { f, repo in
            try await repo.record(session(id: 5, bookUri: uri))
            try await repo.record(session(id: 5, bookUri: uri))
            #expect(try f.column("SELECT id FROM reading_sessions ORDER BY id") == ["1", "2"])
        }
    }

    // MARK: observeSessions(since:)

    @Test("observeSessions orders by startedAt, then id", arguments: Storage.allCases)
    func observeOrder(storage: Storage) async throws {
        try await withRepository(on: storage) { _, repo in
            try await repo.record(session(bookUri: uri, title: "a", startedAt: 100))
            try await repo.record(session(bookUri: uri, title: "c", startedAt: 300))
            try await repo.record(session(bookUri: uri, title: "b", startedAt: 200))
            #expect(await current(repo.observeSessions(since: 0)).map(\.startedAt) == [100, 200, 300])

            try await repo.record(session(bookUri: uri, title: "tieB", startedAt: 50))
            try await repo.record(session(bookUri: uri, title: "tieA", startedAt: 50))
            let list = await current(repo.observeSessions(since: 0))
            #expect(list.map(\.bookTitle) == ["tieB", "tieA", "a", "b", "c"])
            #expect(list.map(\.id) == [4, 5, 1, 3, 2])
        }
    }

    @Test("observeSessions is inclusive at since", arguments: Storage.allCases)
    func observeSinceInclusive(storage: Storage) async throws {
        try await withRepository(on: storage) { _, repo in
            for started: Int64 in [100, 199, 200, 300] {
                try await repo.record(session(bookUri: uri, startedAt: started))
            }
            #expect(await current(repo.observeSessions(since: 200)).map(\.startedAt) == [200, 300])
        }
    }

    @Test("the observed query uses index_reading_sessions_startedAt")
    func observeUsesStartedAtIndex() async throws {
        try await withRepository(on: .inMemory) { f, _ in
            let plan = try await f.database.writer.read { db in
                try Row.fetchAll(
                    db, sql: "EXPLAIN QUERY PLAN " + ReadingSessionRepositoryImpl.observeSQL, arguments: [0]
                ).map { $0["detail"] as String? ?? "" }.joined(separator: "\n")
            }
            // A SEARCH on the bound, not a SCAN that only walks the index for the ORDER BY.
            #expect(plan.contains("SEARCH"))
            #expect(plan.contains("index_reading_sessions_startedAt"))
        }
    }

    // MARK: the stream

    @Test("the stream delivers the current list, then a new list on each record", arguments: Storage.allCases)
    func streamDeliversChanges(storage: Storage) async throws {
        try await withRepository(on: storage) { _, repo in
            try await repo.record(session(bookUri: uri, startedAt: 100))
            let collector = StreamCollector(repo.observeSessions(since: 0))
            defer { collector.stop() }
            await collector.waitFor(count: 1)
            #expect(collector.values.first?.map(\.startedAt) == [100])

            try await repo.record(session(bookUri: uri, startedAt: 200))
            await collector.waitFor(count: 2)
            #expect(collector.values.last?.map(\.startedAt) == [100, 200])
        }
    }

    /// A session before `since` changes the table (the observation re-reads) but not the list.
    @Test("a record that leaves the list unchanged delivers nothing", arguments: Storage.allCases)
    func equalListIsNotDeliveredAgain(storage: Storage) async throws {
        try await withRepository(on: storage) { _, repo in
            try await repo.record(session(bookUri: uri, startedAt: 100))
            let collector = StreamCollector(repo.observeSessions(since: 50))
            defer { collector.stop() }
            await collector.waitFor(count: 1)

            try await repo.record(session(bookUri: uri, startedAt: 10))
            try await repo.record(session(bookUri: uri, startedAt: 200))
            await collector.waitFor(count: 2)

            #expect(collector.values.map { $0.map(\.startedAt) } == [[100], [100, 200]])
        }
    }

    /// The read count on the in-memory queue (`reads`): a record before the stop re-reads, one after
    /// it does not.
    @Test("the stream ends when its collector stops, and the observation with it")
    func endsWhenCollectorStops() async throws {
        try await withRepository(on: .inMemory) { f, repo in
            let log = StatementLog(f.database)
            let collector = StreamCollector(repo.observeSessions(since: 0))
            defer { collector.stop() }
            await collector.waitFor(count: 1)
            try await repo.record(session(bookUri: uri, startedAt: 100))
            await collector.waitFor(count: 2)

            collector.stop()
            await collector.waitForEnd()
            let before = reads(log, ReadingSessionRepositoryImpl.observeSQL)
            try await repo.record(session(bookUri: uri, startedAt: 200))

            #expect(before >= 2)
            #expect(reads(log, ReadingSessionRepositoryImpl.observeSQL) == before)
        }
    }

    @Test("a failed read is reported once, pauses 2 s, and the healed table is observed again",
          arguments: Storage.allCases)
    func failedReadObservesAgain(storage: Storage) async throws {
        let crashes = FakeCrashReporter()
        let pauses = PauseRecorder()
        try await withRepository(on: storage, crashReporter: crashes, pauses: pauses) { f, repo in
            try await repo.record(session(bookUri: uri, startedAt: 100))
            let collector = StreamCollector(repo.observeSessions(since: 0))
            defer { collector.stop() }
            await collector.waitFor(count: 1)

            try await setTableAside("reading_sessions", in: f.database)

            await waitUntil { pauses.requested.count == 1 }
            #expect(pauses.requested == [.seconds(2)])
            #expect(!collector.finished)
            #expect(crashes.calls.count == 1)
            #expect(crashes.calls.first?.message == "Reading sessions read failed")
            #expect(crashes.calls.first?.error is DatabaseError)

            try await restoreTable("reading_sessions", in: f.database)
            pauses.release()
            try await repo.record(session(bookUri: uri, startedAt: 200))
            await collector.waitFor(count: 2)

            #expect(collector.values.map { $0.map(\.startedAt) } == [[100], [100, 200]])
            #expect(crashes.calls.count == 1)
        }
    }

    // MARK: Review Focus 4: the book under the sessions changes

    @Test("a session outlives Remove, the re-import and the hard delete", arguments: Storage.allCases)
    func sessionOutlivesTheBook(storage: Storage) async throws {
        try await withRepository(on: storage) { f, repo in
            try await repo.record(session(bookUri: uri, title: "Kept"))

            try await f.library.removeBook(uri)
            var list = await current(repo.observeSessions(since: 0))
            #expect(list.map(\.bookUri) == [uri])

            // The re-import of a Removed book is the row's upsert: it must not detach the session.
            try await f.library.saveBook(libraryBook(uri, title: "Book"))
            list = await current(repo.observeSessions(since: 0))
            #expect(list.map(\.bookUri) == [uri])
            #expect(try f.column("SELECT COUNT(*) FROM reading_sessions") == ["1"])

            try await f.library.deleteBook(uri)
            list = await current(repo.observeSessions(since: 0))
            #expect(list.count == 1)
            #expect(list.first?.bookUri == nil)
            #expect(list.first?.bookTitle == "Kept")
        }
    }

    @Test("a session for a uri with no row, or for nil, is stored with no book", arguments: Storage.allCases)
    func sessionWithoutRowIsStoredWithNoBook(storage: Storage) async throws {
        try await withRepository(on: storage) { f, repo in
            try await repo.record(session(bookUri: "gone", title: "G"))
            try await repo.record(session(bookUri: nil, title: "N"))
            #expect(try f.column("SELECT bookUri FROM reading_sessions ORDER BY id") == [nil, nil])
            #expect(try f.column("SELECT bookTitle FROM reading_sessions ORDER BY id") == ["G", "N"])
        }
    }

    /// What this pins: each record is one self-contained write, so 20 at once on the file-backed pool
    /// (concurrent readers, one writer) all land. GRDB serialises the writes, so the inserts themselves
    /// never interleave; what contention can reveal is a record that reads before it writes (an id or
    /// a check taken in a separate read). It does not prove anything about SQLite under true parallel
    /// writes, which GRDB never makes.
    @Test("20 concurrent records leave 20 rows")
    func concurrentRecords() async throws {
        try await withRepository(on: .file) { f, repo in
            try await withThrowingTaskGroup(of: Void.self) { group in
                for index in 0..<20 {
                    group.addTask {
                        try await repo.record(self.session(bookUri: self.uri, startedAt: Int64(index)))
                    }
                }
                try await group.waitForAll()
            }
            #expect(try f.column("SELECT COUNT(*) FROM reading_sessions") == ["20"])
        }
    }

    @Test("10,000 sessions: the first value has them all, in order")
    func tenThousandSessions() async throws {
        try await withRepository(on: .file) { f, repo in
            let total = 10_000
            try await f.database.writer.write { db in
                // Written newest first, so the order comes from the query, not from the ids.
                for index in stride(from: total - 1, through: 0, by: -1) {
                    try db.execute(
                        sql: """
                            INSERT INTO reading_sessions (bookUri, bookTitle, sourceLang, startedAt, endedAt,
                                durationSeconds, paragraphsRead) VALUES (?, 'T', 'en', ?, ?, 60, 1)
                            """,
                        arguments: [uri, index, index + 60_000])
                }
            }
            let list = await current(repo.observeSessions(since: 0))
            #expect(list.count == total)
            #expect(list.map(\.startedAt) == (0..<Int64(total)).map { $0 })
        }
    }
}

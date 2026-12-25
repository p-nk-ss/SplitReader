import Foundation
import GRDB
import MirrolitCore

/// The reading sessions on the app database: a port of `ReadingSessionRepositoryImpl.kt` with
/// `ReadingSessionDao.kt`'s insert and, in place of its three aggregates, one observed query of the rows
/// since a bound (Plan 4D "Differs from Android" 1: the statistics are Core's `ReadingStats`).
///
/// Differs 4: the insert names the book through `(SELECT uri FROM books WHERE uri = ?)`, so a session for
/// a book whose row is gone is kept with no book (Android's insert fails its foreign key).
public final class ReadingSessionRepositoryImpl: ReadingSessionRepository {
    private let database: AppDatabase
    private let crashReporter: any CrashReporter

    /// The observed statement; `startedAt >= ?` is served by `index_reading_sessions_startedAt`.
    static let observeSQL = "SELECT * FROM reading_sessions WHERE startedAt >= ? ORDER BY startedAt, id"

    private let pause: @Sendable (Duration) async throws -> Void

    /// `pause`: the wait between a failed read and the next observation (tests inject it).
    public init(
        database: AppDatabase, crashReporter: any CrashReporter = .none,
        pause: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.database = database
        self.crashReporter = crashReporter
        self.pause = pause
    }

    public func record(_ session: ReadingSession) async throws {
        try await database.writer.write { db in
            try db.execute(
                sql: """
                    INSERT INTO reading_sessions (bookUri, bookTitle, sourceLang, startedAt, endedAt,
                        durationSeconds, paragraphsRead)
                    VALUES ((SELECT uri FROM books WHERE uri = ?), ?, ?, ?, ?, ?, ?)
                    """,
                arguments: [
                    session.bookUri, session.bookTitle, session.sourceLang, session.startedAt, session.endedAt,
                    session.durationSeconds, session.paragraphsRead,
                ])
        }
    }

    /// Never ends by itself (`ObservedValues`): a failed read is reported once per outage as "Reading
    /// sessions read failed" and observed again.
    public func observeSessions(since: Int64) -> AsyncStream<[ReadingSession]> {
        let crashReporter = crashReporter
        return ObservedValues.stream(
            in: database.writer, queueLabel: "ReadingSessionRepositoryImpl.observe", pause: pause,
            report: { crashReporter.recordNonFatal($0, message: "Reading sessions read failed") },
            fetch: { db in
                try ReadingSessionRecord.fetchAll(db, sql: Self.observeSQL, arguments: [since]).map { $0.toDomain() }
            })
    }
}

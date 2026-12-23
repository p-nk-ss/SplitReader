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

    public init(database: AppDatabase, crashReporter: any CrashReporter = .none) {
        self.database = database
        self.crashReporter = crashReporter
    }

    /// Every observation error: reported as "Reading sessions read failed" unless a cancellation; the
    /// stream ends.
    static func readFailed(
        _ error: any Error, crashReporter: any CrashReporter,
        continuation: AsyncStream<[ReadingSession]>.Continuation
    ) {
        if !(error is CancellationError) {
            crashReporter.recordNonFatal(error, message: "Reading sessions read failed")
        }
        continuation.finish()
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

    public func observeSessions(since: Int64) -> AsyncStream<[ReadingSession]> {
        let crashReporter = crashReporter
        let observation = ValueObservation.tracking { db in
            try ReadingSessionRecord.fetchAll(db, sql: Self.observeSQL, arguments: [since]).map { $0.toDomain() }
        }.removeDuplicates()
        let (stream, continuation) = AsyncStream.makeStream(of: [ReadingSession].self)
        let cancellable = observation.start(
            in: database.writer,
            scheduling: .async(onQueue: DispatchQueue(label: "ReadingSessionRepositoryImpl.observe")),
            onError: { Self.readFailed($0, crashReporter: crashReporter, continuation: continuation) },
            onChange: { continuation.yield($0) })
        continuation.onTermination = { _ in cancellable.cancel() }
        return stream
    }
}

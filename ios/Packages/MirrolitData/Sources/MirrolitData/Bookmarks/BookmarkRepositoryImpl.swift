import Foundation
import GRDB
import MirrolitCore

/// The bookmarks on the app database: a port of `BookmarkRepositoryImpl.kt` with `BookmarkDao.kt`'s
/// statements, without `toggle` and the legacy `listForBook` / `replaceForBook`.
///
/// Differs from Android: `add` inserts only when no bookmark is at those coordinates, check and
/// insert in one statement (Android's `toggle` is a find, then an insert, with no transaction, and
/// a quick double tap can leave two rows: BMK-012). There is no unique index; the write prevents
/// the duplicate.
public final class BookmarkRepositoryImpl: BookmarkRepository {
    private let database: AppDatabase
    private let crashReporter: any CrashReporter
    private let now: @Sendable () -> Int64
    private let pause: @Sendable (Duration) async throws -> Void

    /// `pause`: the wait between a failed read and the next observation (tests inject it).
    public init(
        database: AppDatabase,
        crashReporter: any CrashReporter = .none,
        now: @escaping @Sendable () -> Int64 = { Int64((Date().timeIntervalSince1970 * 1000).rounded(.down)) },
        pause: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.database = database
        self.crashReporter = crashReporter
        self.now = now
        self.pause = pause
    }

    /// Never ends by itself (`ObservedValues`): a failed read is reported once per outage as
    /// "Bookmarks read failed" and observed again; an equal list is not delivered again.
    public func observeForBook(_ uri: String) -> AsyncStream<[Bookmark]> {
        let crashReporter = crashReporter
        return ObservedValues.stream(
            in: database.writer, queueLabel: "BookmarkRepositoryImpl.observeForBook", pause: pause,
            report: { crashReporter.recordNonFatal($0, message: "Bookmarks read failed") },
            fetch: { db in
                try BookmarkRecord
                    .fetchAll(
                        db, sql: "SELECT * FROM bookmarks WHERE bookUri = ? ORDER BY chapterIndex, paragraphIndex",
                        arguments: [uri])
                    .map { $0.toDomain() }
            })
    }

    /// Throws (a foreign-key failure) when the book has no row; then nothing is written.
    public func add(_ bookUri: String, chapterIndex: Int, paragraphIndex: Int) async throws {
        let timestamp = now()
        try await database.writer.write { db in
            try db.execute(
                sql: """
                    INSERT INTO bookmarks (bookUri, chapterIndex, paragraphIndex, label, createdAt)
                    SELECT ?, ?, ?, NULL, ?
                    WHERE NOT EXISTS (
                        SELECT 1 FROM bookmarks WHERE bookUri = ? AND chapterIndex = ? AND paragraphIndex = ?)
                    """,
                arguments: [bookUri, chapterIndex, paragraphIndex, timestamp, bookUri, chapterIndex, paragraphIndex])
        }
    }

    public func remove(_ bookUri: String, chapterIndex: Int, paragraphIndex: Int) async throws {
        try await database.writer.write { db in
            try db.execute(
                sql: "DELETE FROM bookmarks WHERE bookUri = ? AND chapterIndex = ? AND paragraphIndex = ?",
                arguments: [bookUri, chapterIndex, paragraphIndex])
        }
    }
}

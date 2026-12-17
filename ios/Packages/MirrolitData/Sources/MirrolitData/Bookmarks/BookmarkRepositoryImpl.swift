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

    public init(
        database: AppDatabase,
        crashReporter: any CrashReporter = .none,
        now: @escaping @Sendable () -> Int64 = { Int64((Date().timeIntervalSince1970 * 1000).rounded(.down)) }
    ) {
        self.database = database
        self.crashReporter = crashReporter
        self.now = now
    }

    /// Where every observation error of `observeForBook` goes: a failed read is reported, a
    /// cancellation is not; either way the stream ends.
    static func readFailed(
        _ error: any Error, crashReporter: any CrashReporter,
        continuation: AsyncStream<[Bookmark]>.Continuation
    ) {
        if !(error is CancellationError) {
            crashReporter.recordNonFatal(error, message: "Bookmarks read failed")
        }
        continuation.finish()
    }

    public func observeForBook(_ uri: String) -> AsyncStream<[Bookmark]> {
        let crashReporter = crashReporter
        let observation = ValueObservation.tracking { db in
            try BookmarkRecord
                .fetchAll(
                    db, sql: "SELECT * FROM bookmarks WHERE bookUri = ? ORDER BY chapterIndex, paragraphIndex",
                    arguments: [uri])
                .map { $0.toDomain() }
        }.removeDuplicates()
        let (stream, continuation) = AsyncStream.makeStream(of: [Bookmark].self)
        let cancellable = observation.start(
            in: database.writer,
            scheduling: .async(onQueue: DispatchQueue(label: "BookmarkRepositoryImpl.observeForBook")),
            onError: { Self.readFailed($0, crashReporter: crashReporter, continuation: continuation) },
            onChange: { continuation.yield($0) })
        continuation.onTermination = { _ in cancellable.cancel() }
        return stream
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

import Foundation
import GRDB
import MirrolitCore

/// The translation cache on the app database: `TranslationDao.kt` (`getCached`, `insert` with
/// REPLACE, `clearAll`, `observeCount`). No eviction. `targetLanguage` and `timestamp` are written
/// and never read, as on Android.
///
/// A failed read answers "not cached" and a failed write stores nothing: the cache is an
/// optimisation, a translation never fails because of it. Every database error is recorded as a
/// non-fatal (as the library store does), so a full disk or a damaged database is not silent.
public struct TranslationCacheStore: TranslationCache {
    private let database: AppDatabase
    private let crashReporter: any CrashReporter
    private let now: @Sendable () -> Int64

    public init(database: AppDatabase, crashReporter: any CrashReporter = .none) {
        self.init(
            database: database, crashReporter: crashReporter,
            now: { Int64((Date().timeIntervalSince1970 * 1000).rounded(.down)) })
    }

    init(
        database: AppDatabase, crashReporter: any CrashReporter = .none,
        now: @escaping @Sendable () -> Int64
    ) {
        self.database = database
        self.crashReporter = crashReporter
        self.now = now
    }

    /// Records a database error (a cancellation is not one).
    private func report(_ error: any Error, _ message: String) {
        if !(error is CancellationError) { crashReporter.recordNonFatal(error, message: message) }
    }

    public func cached(_ id: String) async -> (original: String, translated: String)? {
        do {
            let hit = try await database.writer.read { db -> Hit? in
                try Row.fetchOne(
                    db, sql: "SELECT originalText, translatedText FROM translation_cache WHERE id = ?",
                    arguments: [id]
                ).map { Hit(original: $0["originalText"], translated: $0["translatedText"]) }
            }
            return hit.map { ($0.original, $0.translated) }
        } catch {
            report(error, "Translation cache read failed")
            return nil
        }
    }

    private struct Hit: Sendable {
        let original: String
        let translated: String
    }

    public func insert(id: String, original: String, translated: String, target: String) async {
        let timestamp = now()
        do {
            try await database.writer.write { db in
                try db.execute(
                    sql: """
                        INSERT OR REPLACE INTO translation_cache (id, originalText, translatedText, targetLanguage, timestamp)
                        VALUES (?, ?, ?, ?, ?)
                        """,
                    arguments: [id, original, translated, target, timestamp])
            }
        } catch {
            report(error, "Translation cache write failed")
        }
    }

    /// The row count now, then whenever a change of the table changes it. The observation is
    /// cancelled when the stream ends: the consumer's task is cancelled or the stream value is
    /// released. A failed read is recorded and ends the stream. Only the newest count is kept for a
    /// slow consumer.
    public func count() -> AsyncStream<Int> { count(didCancel: {}) }

    /// `count()`, telling `didCancel` when the observation is cancelled (tests).
    func count(didCancel: @escaping @Sendable () -> Void) -> AsyncStream<Int> {
        let observation = ValueObservation
            .tracking { db in
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM translation_cache") ?? 0
            }
            .removeDuplicates()
            .handleEvents(didCancel: didCancel)
        let (stream, continuation) = AsyncStream.makeStream(
            of: Int.self, bufferingPolicy: .bufferingNewest(1))
        let cancellable = observation.start(
            in: database.writer,
            scheduling: .async(onQueue: DispatchQueue(label: "TranslationCacheStore.count")),
            onError: { error in
                report(error, "Translation cache count failed")
                continuation.finish()
            },
            onChange: { continuation.yield($0) })
        continuation.onTermination = { _ in cancellable.cancel() }
        return stream
    }

    public func clearAll() async {
        do {
            try await database.writer.write { db in
                try db.execute(sql: "DELETE FROM translation_cache")
            }
        } catch {
            report(error, "Translation cache clear failed")
        }
    }
}

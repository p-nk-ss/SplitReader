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
    private let pause: @Sendable (Duration) async throws -> Void

    public init(database: AppDatabase, crashReporter: any CrashReporter = .none) {
        self.init(
            database: database, crashReporter: crashReporter,
            now: { Int64((Date().timeIntervalSince1970 * 1000).rounded(.down)) })
    }

    /// `pause`: the wait between a failed count read and the next observation (tests inject it).
    init(
        database: AppDatabase, crashReporter: any CrashReporter = .none,
        now: @escaping @Sendable () -> Int64,
        pause: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.database = database
        self.crashReporter = crashReporter
        self.now = now
        self.pause = pause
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

    /// The row count now, then whenever a change of the table changes it. Never ends by itself
    /// (`ObservedValues`): a failed read is reported once per outage as "Translation cache count
    /// failed" and observed again; the observation is cancelled when the consumer's task is cancelled
    /// or the stream value is released. Only the newest count is kept for a slow consumer.
    public func count() -> AsyncStream<Int> {
        let crashReporter = crashReporter
        return ObservedValues.stream(
            in: database.writer, queueLabel: "TranslationCacheStore.count",
            bufferingPolicy: .bufferingNewest(1), pause: pause,
            report: { crashReporter.recordNonFatal($0, message: "Translation cache count failed") },
            fetch: { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM translation_cache") ?? 0 })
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

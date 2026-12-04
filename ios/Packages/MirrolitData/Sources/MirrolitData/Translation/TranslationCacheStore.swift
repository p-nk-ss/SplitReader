import Foundation
import GRDB
import MirrolitCore

/// The translation cache on the app database: `TranslationDao.kt` (`getCached`, `insert` with
/// REPLACE, `clearAll`, `observeCount`). No eviction. `targetLanguage` and `timestamp` are written
/// and never read, as on Android.
///
/// A failed read answers "not cached" and a failed write stores nothing: the cache is an
/// optimisation, a translation never fails because of it.
public struct TranslationCacheStore: TranslationCache {
    private let database: AppDatabase
    private let now: @Sendable () -> Int64

    public init(database: AppDatabase) {
        self.init(database: database, now: { Int64((Date().timeIntervalSince1970 * 1000).rounded(.down)) })
    }

    init(database: AppDatabase, now: @escaping @Sendable () -> Int64) {
        self.database = database
        self.now = now
    }

    public func cached(_ id: String) async -> (original: String, translated: String)? {
        let hit = try? await database.writer.read { db -> Hit? in
            try Row.fetchOne(
                db, sql: "SELECT originalText, translatedText FROM translation_cache WHERE id = ?",
                arguments: [id]
            ).map { Hit(original: $0["originalText"], translated: $0["translatedText"]) }
        }
        guard let hit else { return nil }
        return (hit.original, hit.translated)
    }

    private struct Hit: Sendable {
        let original: String
        let translated: String
    }

    public func insert(id: String, original: String, translated: String, target: String) async {
        let timestamp = now()
        try? await database.writer.write { db in
            try db.execute(
                sql: """
                    INSERT OR REPLACE INTO translation_cache (id, originalText, translatedText, targetLanguage, timestamp)
                    VALUES (?, ?, ?, ?, ?)
                    """,
                arguments: [id, original, translated, target, timestamp])
        }
    }

    /// The row count now, then after every change of the table. The stream ends (and its
    /// observation is cancelled) when its consumer stops; a failed read ends it too.
    public func count() -> AsyncStream<Int> { count(didCancel: {}) }

    /// `count()`, telling `didCancel` when the observation is cancelled (tests).
    func count(didCancel: @escaping @Sendable () -> Void) -> AsyncStream<Int> {
        let observation = ValueObservation
            .tracking { db in
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM translation_cache") ?? 0
            }
            .handleEvents(didCancel: didCancel)
        let (stream, continuation) = AsyncStream.makeStream(of: Int.self)
        let cancellable = observation.start(
            in: database.writer,
            scheduling: .async(onQueue: DispatchQueue(label: "TranslationCacheStore.count")),
            onError: { _ in continuation.finish() },
            onChange: { continuation.yield($0) })
        continuation.onTermination = { _ in cancellable.cancel() }
        return stream
    }

    public func clearAll() async {
        try? await database.writer.write { db in
            try db.execute(sql: "DELETE FROM translation_cache")
        }
    }
}

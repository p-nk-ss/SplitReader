import Foundation
import GRDB
import MirrolitCore
import Testing
@testable import MirrolitData

struct TranslationCacheStoreTests {
    private func makeStore() throws -> (TranslationCacheStore, AppDatabase) {
        let database = try AppDatabase.inMemory()
        return (TranslationCacheStore(database: database), database)
    }

    @Test("insert then cached returns both texts")
    func insertThenCached() async throws {
        let (store, _) = try makeStore()
        await store.insert(id: "a", original: "Hello", translated: "Привет", target: "ru")
        let hit = await store.cached("a")
        #expect(hit?.original == "Hello")
        #expect(hit?.translated == "Привет")
        #expect(await store.cached("b") == nil)
    }

    @Test("the same id replaces the row")
    func replaceKeepsOneRow() async throws {
        let (store, database) = try makeStore()
        await store.insert(id: "a", original: "x", translated: "1", target: "ru")
        await store.insert(id: "a", original: "x", translated: "2", target: "ru")
        #expect(await store.cached("a")?.translated == "2")
        let rows = try await database.writer.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM translation_cache") }
        #expect(rows == 1)
    }

    @Test("the timestamp is the injected now in milliseconds")
    func timestampIsNow() async throws {
        let database = try AppDatabase.inMemory()
        let store = TranslationCacheStore(database: database, now: { 1_234_567 })
        await store.insert(id: "a", original: "x", translated: "y", target: "ru")
        let stamp = try await database.writer.read { try Int64.fetchOne($0, sql: "SELECT timestamp FROM translation_cache") }
        #expect(stamp == 1_234_567)
    }

    @Test("count emits 0, 1, then 0 after clearAll")
    func countFollowsTable() async throws {
        let (store, _) = try makeStore()
        let collector = StreamCollector(store.count())
        defer { collector.stop() }
        await collector.waitFor(count: 1)
        await store.insert(id: "a", original: "x", translated: "y", target: "ru")
        await collector.waitFor(count: 2)
        await store.clearAll()
        await collector.waitFor(count: 3)
        #expect(collector.values == [0, 1, 0])
    }

    @Test("count cancels its observation when its consumer stops")
    func countEndsWithConsumer() async throws {
        final class Flag: @unchecked Sendable {
            private let lock = NSLock()
            private var set = false
            var isSet: Bool { lock.withLock { set } }
            func raise() { lock.withLock { set = true } }
        }
        let (store, _) = try makeStore()
        let cancelled = Flag()
        let stream = store.count(didCancel: { cancelled.raise() })
        let collector = StreamCollector(stream)
        await collector.waitFor(count: 1)
        collector.stop()
        for _ in 0..<2_000 where !cancelled.isSet { try await Task.sleep(for: .milliseconds(1)) }
        #expect(cancelled.isSet)
    }

    @Test("an apostrophe, emoji and 100,000 characters round-trip exactly")
    func roundTrip() async throws {
        let (store, _) = try makeStore()
        let texts = [
            "it's a 'quoted' \"text\"; DROP TABLE x;--", "👨‍👩‍👧 🇷🇺 é e\u{301}",
            String(repeating: "ab😀", count: 25_000),
        ]
        #expect(texts[2].utf16.count == 100_000)
        for (index, text) in texts.enumerated() {
            await store.insert(id: "k\(index)", original: text, translated: text + "!", target: "ru")
            let hit = await store.cached("k\(index)")
            #expect(hit.map { Array($0.original.unicodeScalars) } == Array(text.unicodeScalars))
            #expect(hit.map { Array($0.translated.unicodeScalars) } == Array((text + "!").unicodeScalars))
        }
    }

    @Test("a text with a NUL in the middle round-trips exactly")
    func nulRoundTrip() async throws {
        let (store, _) = try makeStore()
        let text = "before\u{0}after"
        await store.insert(id: "n", original: text, translated: "до\u{0}после", target: "ru")
        let hit = await store.cached("n")
        #expect(hit.map { Array($0.original.unicodeScalars) } == Array(text.unicodeScalars))
        #expect(hit.map { Array($0.translated.unicodeScalars) } == Array("до\u{0}после".unicodeScalars))
    }

    @Test("the production clock writes milliseconds")
    func productionClockIsMilliseconds() async throws {
        let database = try AppDatabase.inMemory()
        let before = Date().timeIntervalSince1970 * 1000
        await TranslationCacheStore(database: database).insert(
            id: "a", original: "x", translated: "y", target: "ru")
        let after = Date().timeIntervalSince1970 * 1000
        let stamp = try await database.writer.read { try Int64.fetchOne($0, sql: "SELECT timestamp FROM translation_cache") }
        let written = try #require(stamp)
        #expect(Double(written) >= before.rounded(.down) && Double(written) <= after.rounded(.up))
    }

    @Test("a broken database: cached is nil, insert and clearAll do not trap, each failure is reported once")
    func brokenDatabaseIsReported() async throws {
        let database = try AppDatabase.inMemory()
        let crashes = FakeCrashReporter()
        let store = TranslationCacheStore(database: database, crashReporter: crashes)
        try await database.writer.write { try $0.execute(sql: "DROP TABLE translation_cache") }

        #expect(await store.cached("a") == nil)
        await store.insert(id: "a", original: "x", translated: "y", target: "ru")
        await store.clearAll()

        #expect(crashes.calls.map(\.message) == [
            "Translation cache read failed", "Translation cache write failed", "Translation cache clear failed",
        ])
        #expect(crashes.calls.allSatisfy { $0.error is DatabaseError })
    }

    @Test("a failed count read is reported and ends the stream")
    func failedCountIsReported() async throws {
        let database = try AppDatabase.inMemory()
        let crashes = FakeCrashReporter()
        let store = TranslationCacheStore(database: database, crashReporter: crashes)
        // The count's very first read cannot run: the table is not there.
        try await database.writer.write { try $0.execute(sql: "DROP TABLE translation_cache") }
        let collector = StreamCollector(store.count())
        defer { collector.stop() }
        await collector.waitForEnd()
        #expect(collector.values.isEmpty)
        #expect(crashes.calls.map(\.message) == ["Translation cache count failed"])
    }

    @Test("a write that leaves the count unchanged is not emitted again")
    func unchangedCountIsNotRepeated() async throws {
        let (store, _) = try makeStore()
        let collector = StreamCollector(store.count())
        defer { collector.stop() }
        await collector.waitFor(count: 1)
        await store.insert(id: "a", original: "x", translated: "1", target: "ru")
        await collector.waitFor(count: 2)
        await store.insert(id: "a", original: "x", translated: "2", target: "ru") // replace: still 1 row
        await store.insert(id: "b", original: "x", translated: "2", target: "ru")
        await collector.waitFor(count: 3)
        #expect(collector.values == [0, 1, 2])
    }
}

import Foundation
import MirrolitCore
import Testing
@testable import MirrolitData

/// The debug override of Phase 1B on the in-memory key-value store (Android: the `entitlement`
/// SharedPreferences flag of `EntitlementRepositoryImpl.kt`; Kotlin has no test of its own for it).
struct EntitlementRepositoryTests {
    @Test("free by default")
    func freeByDefault() async {
        #expect(await EntitlementRepositoryImpl(store: InMemoryKeyValueStore()).isPremium() == false)
    }

    @Test("the debug override makes it premium and is kept across instances")
    func overrideIsKept() async {
        let store = InMemoryKeyValueStore()
        EntitlementRepositoryImpl(store: store).setPremium(true)

        #expect(await EntitlementRepositoryImpl(store: store).isPremium())
        #expect(store.storedKeys == ["is_premium"])
    }

    @Test("premiumUpdates emits the current value, then changes")
    func updatesEmitCurrentThenChanges() async throws {
        let store = CountingStore()
        let repository = EntitlementRepositoryImpl(store: store)
        let collector = StreamCollector(repository.premiumUpdates())
        defer { collector.stop() }
        await collector.waitFor(count: 1)
        #expect(collector.values == [false])

        // A change made through another instance over the same store (the Settings switch and
        // the library each hold one) reaches the stream too.
        let other = EntitlementRepositoryImpl(store: store)
        other.setPremium(true)
        await collector.waitFor(count: 2)
        other.setPremium(true) // the same value again: not a change, nothing emitted
        repository.setPremium(false)
        await collector.waitFor(count: 3)
        // The stream reads the store once when it starts and once for each write it hears: after
        // the fourth read every write above has been read, and whatever it emits is yielded before
        // the marker -- one more change through the same store and stream -- is read.
        await waitUntil { store.reads >= 4 }
        repository.setPremium(true)
        await collector.waitFor(count: 4)
        #expect(collector.values == [false, true, false, true])
    }

    @Test("a stream started on a premium reader starts with true")
    func updatesStartWithStoredValue() async {
        let repository = EntitlementRepositoryImpl(store: InMemoryKeyValueStore())
        repository.setPremium(true)
        let collector = StreamCollector(repository.premiumUpdates())
        defer { collector.stop() }
        await collector.waitFor(count: 1)
        #expect(collector.values == [true])
    }

    @Test("a stream that is stopped stops following the store")
    func stoppedStreamUnsubscribes() async throws {
        let store = CountingStore()
        let repository = EntitlementRepositoryImpl(store: store)
        let collector = StreamCollector(repository.premiumUpdates())
        await collector.waitFor(count: 1)
        #expect(store.subscriptions == 1)

        collector.stop()
        await collector.waitForEnd()
        await waitUntil { store.subscriptions == 0 }
    }
}

/// An in-memory store that counts its live `changes(of:)` streams and its reads.
private final class CountingStore: KeyValueStore, @unchecked Sendable {
    private let base = InMemoryKeyValueStore()
    private let lock = NSLock()
    private var live = 0
    private var readCount = 0

    var subscriptions: Int { lock.withLock { live } }
    var reads: Int { lock.withLock { readCount } }

    func object(forKey key: String) -> Any? {
        // Counted after the read: a count reached means that read has seen the store.
        let value = base.object(forKey: key)
        lock.withLock { readCount += 1 }
        return value
    }
    func set(_ value: Any?, forKey key: String) { base.set(value, forKey: key) }

    func changes(of key: String) -> AsyncStream<Void> {
        lock.withLock { live += 1 }
        let inner = base.changes(of: key)
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
        let relay = Task {
            for await _ in inner { continuation.yield() }
            continuation.finish()
        }
        continuation.onTermination = { [weak self] _ in
            relay.cancel()
            self?.lock.withLock { self?.live -= 1 }
        }
        return stream
    }
}

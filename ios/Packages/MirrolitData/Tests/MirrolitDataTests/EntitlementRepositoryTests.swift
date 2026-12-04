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
        let store = InMemoryKeyValueStore()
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
        try await Task.sleep(for: .milliseconds(50))
        #expect(collector.values == [false, true, false])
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
        for _ in 0..<1_000 where store.subscriptions > 0 { try await Task.sleep(for: .milliseconds(1)) }
        #expect(store.subscriptions == 0)
    }
}

/// An in-memory store that counts its live `changes(of:)` streams.
private final class CountingStore: KeyValueStore, @unchecked Sendable {
    private let base = InMemoryKeyValueStore()
    private let lock = NSLock()
    private var live = 0

    var subscriptions: Int { lock.withLock { live } }

    func object(forKey key: String) -> Any? { base.object(forKey: key) }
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

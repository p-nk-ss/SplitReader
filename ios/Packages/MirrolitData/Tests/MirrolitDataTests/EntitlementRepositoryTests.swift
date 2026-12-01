import Foundation
import MirrolitCore
import Testing
@testable import MirrolitData

/// The debug override of Phase 1B on a real `UserDefaults` suite (Android: the `entitlement`
/// SharedPreferences flag of `EntitlementRepositoryImpl.kt`; Kotlin has no test of its own for it).
struct EntitlementRepositoryTests {
    @Test("free by default")
    func freeByDefault() async throws {
        try await withDefaults { defaults, _ in
            #expect(await EntitlementRepositoryImpl(defaults: defaults).isPremium() == false)
        }
    }

    @Test("the debug override makes it premium and is kept across instances")
    func overrideIsKept() async throws {
        try await withDefaults { defaults, name in
            EntitlementRepositoryImpl(defaults: defaults).setPremium(true)

            let other = try #require(UserDefaults(suiteName: name))
            #expect(await EntitlementRepositoryImpl(defaults: other).isPremium())
            #expect(storedKeys(name) == ["is_premium"])
        }
    }

    @Test("premiumUpdates emits the current value, then changes")
    func updatesEmitCurrentThenChanges() async throws {
        try await withDefaults { defaults, name in
            let repository = EntitlementRepositoryImpl(defaults: defaults)
            let collector = StreamCollector(repository.premiumUpdates())
            defer { collector.stop() }
            await collector.waitFor(count: 1)
            #expect(collector.values == [false])

            // A change made through another instance over the same suite (the Settings switch and
            // the library each hold one) reaches the stream too.
            let other = EntitlementRepositoryImpl(defaults: try #require(UserDefaults(suiteName: name)))
            other.setPremium(true)
            await collector.waitFor(count: 2)
            other.setPremium(true) // the same value again: not a change, nothing emitted
            repository.setPremium(false)
            await collector.waitFor(count: 3)
            try await Task.sleep(for: .milliseconds(50))
            #expect(collector.values == [false, true, false])
        }
    }

    @Test("a stream started on a premium reader starts with true")
    func updatesStartWithStoredValue() async throws {
        try await withDefaults { defaults, _ in
            let repository = EntitlementRepositoryImpl(defaults: defaults)
            repository.setPremium(true)
            let collector = StreamCollector(repository.premiumUpdates())
            defer { collector.stop() }
            await collector.waitFor(count: 1)
            #expect(collector.values == [true])
        }
    }
}

import Foundation
import MirrolitCore

/// The premium entitlement of Phase 1B: the debug override only, a flag in a key-value store (the
/// app: the `UserDefaults` suite `suiteName`) under `key` (Android's `entitlement` / `is_premium`).
/// The purchase arrives in Phase 5 behind the same port.
///
/// `premiumUpdates` follows the store's `changes(of:)`, so a change made through any instance over
/// the same store (the Settings switch holds its own) reaches every stream. Like Android's
/// `StateFlow`, a stream starts with the current value and then emits only when the value changes.
public final class EntitlementRepositoryImpl: EntitlementRepository {
    public static let suiteName = "entitlement"
    static let key = "is_premium"

    private let store: any KeyValueStore

    public init(store: any KeyValueStore) {
        self.store = store
    }

    public func isPremium() async -> Bool { Self.premium(in: store) }

    public func premiumUpdates() -> AsyncStream<Bool> {
        // Subscribed before the first read, so a write racing the subscription is not missed.
        let changes = store.changes(of: Self.key)
        let (stream, continuation) = AsyncStream.makeStream(of: Bool.self)
        let first = Self.premium(in: store)
        continuation.yield(first)
        let follow = Task { [store] in
            var last = first
            for await _ in changes {
                let value = Self.premium(in: store)
                if value != last {
                    last = value
                    continuation.yield(value)
                }
            }
        }
        continuation.onTermination = { _ in follow.cancel() }
        return stream
    }

    public func setPremium(_ premium: Bool) {
        store.set(premium, forKey: Self.key)
    }

    private static func premium(in store: any KeyValueStore) -> Bool {
        (store.object(forKey: key) as? NSNumber)?.boolValue ?? false
    }
}

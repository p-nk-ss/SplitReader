import Foundation
import MirrolitCore

/// The premium entitlement of Phase 1B: the debug override only, a flag in the `UserDefaults` suite
/// `suiteName` under `key` (Android's `entitlement` / `is_premium`). The purchase arrives in Phase 5
/// behind the same port.
///
/// `premiumUpdates` observes the key with key-value observing on the `UserDefaults`, so a change made
/// through any instance over the same suite in this process (the Settings switch holds its own)
/// reaches every stream. Like Android's `StateFlow`, a stream emits only when the value changes.
///
/// `@unchecked Sendable`: its only state is the `UserDefaults`, which is thread-safe.
public final class EntitlementRepositoryImpl: EntitlementRepository, @unchecked Sendable {
    public static let suiteName = "entitlement"
    static let key = "is_premium"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    public func isPremium() async -> Bool { defaults.bool(forKey: Self.key) }

    public func premiumUpdates() -> AsyncStream<Bool> {
        let (stream, continuation) = AsyncStream.makeStream(of: Bool.self)
        let observer = PremiumObserver(defaults: defaults, continuation: continuation)
        defaults.addObserver(observer, forKeyPath: Self.key, options: [], context: nil)
        observer.emitCurrent()
        continuation.onTermination = { _ in observer.detach() }
        return stream
    }

    public func setPremium(_ premium: Bool) {
        defaults.set(premium, forKey: Self.key)
    }
}

/// Feeds one `premiumUpdates` stream: the value read from the defaults on every notification,
/// skipping repeats. The lock keeps the first value first when a change races the subscription.
private final class PremiumObserver: NSObject, @unchecked Sendable {
    private let defaults: UserDefaults
    private let continuation: AsyncStream<Bool>.Continuation
    private let lock = NSLock()
    private var last: Bool?

    init(defaults: UserDefaults, continuation: AsyncStream<Bool>.Continuation) {
        self.defaults = defaults
        self.continuation = continuation
    }

    func detach() {
        defaults.removeObserver(self, forKeyPath: EntitlementRepositoryImpl.key)
    }

    func emitCurrent() {
        lock.withLock {
            let value = defaults.bool(forKey: EntitlementRepositoryImpl.key)
            if value != last {
                last = value
                continuation.yield(value)
            }
        }
    }

    override func observeValue(
        forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?,
        context: UnsafeMutableRawPointer?
    ) {
        emitCurrent()
    }
}

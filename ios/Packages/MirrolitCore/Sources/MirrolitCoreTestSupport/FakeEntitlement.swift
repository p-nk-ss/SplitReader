import Foundation
import MirrolitCore

/// The entitlement as a value with its subscribers: `setPremium` reaches every `premiumUpdates`.
public final class FakeEntitlement: EntitlementRepository, @unchecked Sendable {
    private let lock = NSLock()
    private var premium: Bool
    private var subscribers: [UUID: AsyncStream<Bool>.Continuation] = [:]

    public init(premium: Bool = false) { self.premium = premium }

    public func isPremium() async -> Bool { lock.withLock { premium } }

    public func premiumUpdates() -> AsyncStream<Bool> {
        let (stream, continuation) = AsyncStream.makeStream(of: Bool.self)
        let id = UUID()
        continuation.onTermination = { [weak self] _ in self?.lock.withLock { _ = self?.subscribers.removeValue(forKey: id) } }
        lock.withLock {
            subscribers[id] = continuation
            continuation.yield(premium)
        }
        return stream
    }

    public func setPremium(_ premium: Bool) {
        let continuations = lock.withLock { () -> [AsyncStream<Bool>.Continuation] in
            self.premium = premium
            return Array(subscribers.values)
        }
        continuations.forEach { $0.yield(premium) }
    }
}

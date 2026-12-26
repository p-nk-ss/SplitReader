import Foundation
import MirrolitCore

/// The entitlement as a value with its subscribers, following `EntitlementRepositoryImpl`'s rules
/// (its contract suite in Data's tests runs both): `premiumUpdates` gives the current value first,
/// then only a change — never a value equal to the last it delivered — and `setPremium` reaches
/// every stream. Every value is yielded under the lock that stores it, so two concurrent
/// `setPremium` calls reach every consumer in the order they were stored (a consumer ends on the
/// stored value).
public final class FakeEntitlement: EntitlementRepository, @unchecked Sendable {
    private struct Subscriber {
        let continuation: AsyncStream<Bool>.Continuation
        var last: Bool
    }

    private let lock = NSRecursiveLock()
    private var premium: Bool
    private var subscribers: [UUID: Subscriber] = [:]

    public init(premium: Bool = false) { self.premium = premium }

    public func isPremium() async -> Bool { lock.withLock { premium } }

    public func premiumUpdates() -> AsyncStream<Bool> {
        let (stream, continuation) = AsyncStream.makeStream(of: Bool.self)
        let id = UUID()
        continuation.onTermination = { [weak self] _ in self?.lock.withLock { _ = self?.subscribers.removeValue(forKey: id) } }
        lock.withLock {
            subscribers[id] = Subscriber(continuation: continuation, last: premium)
            continuation.yield(premium)
        }
        return stream
    }

    public func setPremium(_ premium: Bool) {
        lock.withLock {
            self.premium = premium
            for (id, subscriber) in subscribers where subscriber.last != premium {
                subscribers[id]?.last = premium
                subscriber.continuation.yield(premium)
            }
        }
    }
}

import Foundation
import MirrolitCore

/// The entitlement as a value with its subscribers, following `EntitlementRepositoryImpl`'s rules
/// (its contract suite in Data's tests runs both): `premiumUpdates` gives the current value first,
/// then only a change — never a value equal to the last it delivered — and `setPremium` reaches
/// every stream. Every value is yielded under the lock that stores it, so two concurrent
/// `setPremium` calls reach every consumer in the order they were stored (a consumer ends on the
/// stored value). A stream's end takes no lock a yield is made under (`StreamEnd`).
public final class FakeEntitlement: EntitlementRepository, @unchecked Sendable {
    private struct Subscriber {
        let continuation: AsyncStream<Bool>.Continuation
        let end: StreamEnd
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
        let end = StreamEnd()
        continuation.onTermination = { _ in end.end() }
        lock.withLock {
            dropEnded()
            subscribers[id] = Subscriber(continuation: continuation, end: end, last: premium)
            continuation.yield(premium)
        }
        return stream
    }

    public func setPremium(_ premium: Bool) {
        lock.withLock {
            self.premium = premium
            dropEnded()
            for (id, subscriber) in subscribers where subscriber.last != premium && !subscriber.end.ended {
                subscribers[id]?.last = premium
                subscriber.continuation.yield(premium)
            }
        }
    }

    /// Drops the subscribers whose consumer has ended. Under the lock.
    private func dropEnded() {
        subscribers = subscribers.filter { !$0.value.end.ended }
    }
}

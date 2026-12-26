import Foundation

/// A stream consumer's end, set by its `onTermination` under this flag's own lock and read under the
/// owner's. A stream's end must never take a lock that a yield is made under: the runtime runs a
/// consumer's end while it holds that consumer task's status lock, and a yield that resumes the
/// consumer takes the same status lock, so an end waiting for the owner's lock while a write held it
/// and yielded deadlocked both threads (2026-12-26, `InMemoryDatabaseStreamEndTests`). The owner
/// drops ended registrations lazily, under its own lock, at its next publish, subscribe or count.
final class StreamEnd: @unchecked Sendable {
    private let lock = NSLock()
    private var isEnded = false

    var ended: Bool { lock.withLock { isEnded } }
    func end() { lock.withLock { isEnded = true } }
}

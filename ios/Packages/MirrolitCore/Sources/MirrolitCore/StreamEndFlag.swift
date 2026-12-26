import Foundation

/// A stream consumer's end, set by the stream's `onTermination` under this flag's own lock and read
/// by the publisher under its lock. A stream's end takes no lock a yield is made under: the runtime
/// runs a consumer's end while it holds that consumer task's status lock, and a yield that resumes the
/// consumer takes the same status lock, so an end that waited for the publisher's lock while a publish
/// held it and yielded deadlocked both threads (2026-12-26: `TranslatorSettingsStreamEndTests`,
/// `BergamotModelStoreStreamEndTests`, `ReadingProgressManagerStreamEndTests`). The publisher drops
/// ended registrations lazily, under its own lock, at its next publish, subscribe or count, and never
/// yields to or counts an ended one. The flag's lock is never held while anything else is called.
public final class StreamEndFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var isEnded = false

    public init() {}

    public var ended: Bool { lock.withLock { isEnded } }
    public func end() { lock.withLock { isEnded = true } }
}

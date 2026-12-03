import Foundation

/// The key-value storage under the preference classes (`ReadingProgressManager`,
/// `EntitlementRepositoryImpl`): a `UserDefaults` suite in the app (`UserDefaultsStore`), memory in
/// tests and previews (`InMemoryKeyValueStore`), so no test leaves a suite on disk.
public protocol KeyValueStore: Sendable {
    /// What was stored under `key`, with the type it was stored with (Int, Float or Double, Bool,
    /// String), or nil.
    func object(forKey key: String) -> Any?
    /// Stores `value` under `key`; nil removes the key. Every call is one write, also when the value
    /// does not change.
    func set(_ value: Any?, forKey key: String)
    /// One event per write of `key` made after this call, until the stream is dropped.
    func changes(of key: String) -> AsyncStream<Void>
}

/// The production store: the `UserDefaults` suite `suiteName`. Writes through any
/// `UserDefaultsStore` over the same suite in this process reach every `changes(of:)` stream of it.
///
/// `@unchecked Sendable`: its state is the `UserDefaults` (thread-safe) and the locked `KeyWrites`.
public final class UserDefaultsStore: KeyValueStore, @unchecked Sendable {
    private let defaults: UserDefaults
    private let writes: KeyWrites

    /// Traps on a reserved name (the app's own domain, `NSGlobalDomain`), which no caller uses.
    public init(suiteName: String) {
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            preconditionFailure("no UserDefaults suite \(suiteName)")
        }
        self.defaults = defaults
        writes = SuiteWrites.shared.writes(of: suiteName)
    }

    /// Empties the suite `suiteName` (`-debugFreshData`, before any store over it is opened).
    public static func erase(suiteName: String) {
        UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
    }

    public func object(forKey key: String) -> Any? { defaults.object(forKey: key) }

    public func set(_ value: Any?, forKey key: String) {
        defaults.set(value, forKey: key)
        writes.notify(key)
    }

    public func changes(of key: String) -> AsyncStream<Void> { writes.stream(of: key) }
}

/// The tests' and previews' store: a dictionary in memory.
public final class InMemoryKeyValueStore: KeyValueStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Any] = [:]
    private let writes = KeyWrites()

    public init() {}

    /// The keys stored now, sorted.
    public var storedKeys: [String] { lock.withLock { values.keys.sorted() } }

    public func object(forKey key: String) -> Any? { lock.withLock { values[key] } }

    public func set(_ value: Any?, forKey key: String) {
        lock.withLock { values[key] = value }
        writes.notify(key)
    }

    public func changes(of key: String) -> AsyncStream<Void> { writes.stream(of: key) }
}

/// The `changes(of:)` subscribers of one store (or one suite), by key.
final class KeyWrites: @unchecked Sendable {
    private let lock = NSLock()
    private var subscribers: [String: [UUID: AsyncStream<Void>.Continuation]] = [:]

    func stream(of key: String) -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
        let id = UUID()
        lock.withLock { subscribers[key, default: [:]][id] = continuation }
        continuation.onTermination = { [weak self] _ in
            guard let self else { return }
            lock.withLock { subscribers[key]?[id] = nil }
        }
        return stream
    }

    func notify(_ key: String) {
        let targets = lock.withLock { subscribers[key].map { Array($0.values) } ?? [] }
        for continuation in targets { continuation.yield() }
    }
}

/// One `KeyWrites` per suite name for the process, shared by every `UserDefaultsStore` over it.
private final class SuiteWrites: @unchecked Sendable {
    static let shared = SuiteWrites()

    private let lock = NSLock()
    private var bySuite: [String: KeyWrites] = [:]

    func writes(of suiteName: String) -> KeyWrites {
        lock.withLock {
            if let writes = bySuite[suiteName] { return writes }
            let writes = KeyWrites()
            bySuite[suiteName] = writes
            return writes
        }
    }
}

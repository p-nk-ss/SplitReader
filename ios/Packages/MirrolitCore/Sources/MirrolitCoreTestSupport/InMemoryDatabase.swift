import Foundation
import MirrolitCore

/// The stored data of the in-memory adapters, as the app's one database holds it for the real ones:
/// adapters made over one `InMemoryDatabase` see each other's writes (`FakeBookLibraryRepository(database:)`).
/// An adapter made alone gets its own.
///
/// Every write runs under one recursive lock and then, still under it, tells every live stream, in
/// write order: a stream's first value is computed and yielded under the same lock, so no later
/// value can overtake it, and two writes reach every consumer in the order they were made.
public final class InMemoryDatabase: @unchecked Sendable {
    /// One `books` row, column for column (`coverPath` as given, absolute).
    struct BookRow: Equatable {
        var uri: String
        var title: String
        var author: String
        var coverPath: String?
        var lastOpenedAt: Int64
        var chapterCount: Int
        var synopsis: String?
        var removedAt: Int64?
    }

    private let lock = NSRecursiveLock()
    private var observers: [UUID: () -> Void] = [:]
    /// The `books` table, in insertion order (SQLite's rowid order; the library sorts its reads).
    var books: [BookRow] = []

    /// The time every save, touch and removal is stamped with (epoch ms).
    let now: @Sendable () -> Int64

    /// `now`: the clock of every stamp. By default a clock that moves one millisecond forward on
    /// every read, so every save, touch and removal gets its own time (as Data's `TickingClock`).
    public init(now: (@Sendable () -> Int64)? = nil) {
        if let now {
            self.now = now
        } else {
            let ticks = Ticks()
            self.now = { ticks.next() }
        }
    }

    /// Reads the stored data under the lock.
    func read<T>(_ body: (InMemoryDatabase) throws -> T) rethrows -> T {
        try lock.withLock { try body(self) }
    }

    /// Changes the stored data under the lock, then tells every stream (under it too).
    func write<T>(_ body: (InMemoryDatabase) throws -> T) rethrows -> T {
        try lock.withLock {
            let result = try body(self)
            for observer in observers.values { observer() }
            return result
        }
    }

    /// A live stream of `fetch`: its value now first (unless `deliverFirst` says not), then after
    /// every write the new value, never one equal to the last delivered to this consumer (as Data's
    /// `ObservedValues.stream`). Never ends by itself; the consumer stopping ends its observation.
    func stream<Value: Equatable & Sendable>(
        deliverFirst: Bool = true,
        _ fetch: @escaping (InMemoryDatabase) -> Value
    ) -> AsyncStream<Value> {
        let (stream, continuation) = AsyncStream.makeStream(of: Value.self)
        let id = UUID()
        let last = Box<Value?>(nil)
        let deliver = { [unowned self] in
            let value = fetch(self)
            guard value != last.value else { return }
            last.value = value
            continuation.yield(value)
        }
        continuation.onTermination = { [weak self] _ in
            guard let self else { return }
            lock.withLock { _ = observers.removeValue(forKey: id) }
        }
        lock.withLock {
            observers[id] = deliver
            if deliverFirst { deliver() }
        }
        return stream
    }

    /// How many streams are being observed (a test can see a consumer's end).
    public var observerCount: Int { lock.withLock { observers.count } }
}

/// A mutable value; touched only under the database's lock.
private final class Box<Value>: @unchecked Sendable {
    var value: Value
    init(_ value: Value) { self.value = value }
}

private final class Ticks: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int64 = 1_000

    func next() -> Int64 { lock.withLock { value += 1; return value } }
}

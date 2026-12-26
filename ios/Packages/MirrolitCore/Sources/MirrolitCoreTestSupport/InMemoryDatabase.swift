import Foundation
import MirrolitCore

/// The stored data of the in-memory adapters, as the app's one database holds it for the real ones:
/// adapters made over one `InMemoryDatabase` see each other's writes (`FakeBookLibraryRepository(database:)`,
/// `FakeBookmarkRepository(database:)`, `FakeSavedWordRepository(database:)`,
/// `FakeReadingSessionRepository(database:)`). An adapter made alone gets its own.
///
/// Relations between the tables hold only in a database a test makes (`InMemoryDatabase()`), shared by
/// the adapters made over it, as the schema's foreign keys do: deleting a book deletes its bookmarks and
/// leaves its saved words and reading sessions with no book; a bookmark or a saved word for a book with
/// no row is refused (`ForeignKeyFailure`); a reading session for a book with no row is stored with
/// none. The database an adapter makes for itself checks none of this, so a test of one adapter needs
/// no book row. (The schema's `notes` table has no Core port, so no adapter holds notes.)
///
/// Every write runs under one recursive lock and then, still under it, tells every live stream, in
/// write order: a stream's first value is computed and yielded under the same lock, so no later
/// value can overtake it, and two writes reach every consumer in the order they were made.
///
/// A stream's end never takes that lock: it only marks its observation ended (the observation's own
/// lock), and the ended ones are dropped under the database lock by the next write, stream, hold,
/// release or count. The runtime runs a consumer's end while it holds that consumer task's status
/// lock, and a yield that resumes the consumer takes the same status lock; an end that waited for the
/// database lock while a write held it and yielded to that consumer deadlocked both threads (seen in
/// the app's tests, 2026-12-26: `InMemoryDatabaseStreamEndTests`). A stream's storage and its observation
/// hold each other (the end handler keeps the observation, whose `deliver` keeps the continuation) until
/// the stream terminates; a stream kept alive and never iterated keeps its observation, as before.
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

    /// One live stream.
    private final class Observation: @unchecked Sendable {
        let owner: ObjectIdentifier?
        let tag: Int
        var held: Bool
        let deliver: () -> Void
        /// Set by the consumer's end, under its own lock (never the database's: see the type's note).
        private let endLock = NSLock()
        private var isEnded = false

        var ended: Bool { endLock.withLock { isEnded } }
        func end() { endLock.withLock { isEnded = true } }

        init(owner: ObjectIdentifier?, tag: Int, held: Bool, deliver: @escaping () -> Void) {
            self.owner = owner
            self.tag = tag
            self.held = held
            self.deliver = deliver
        }
    }

    private let lock = NSRecursiveLock()
    private var observers: [UUID: Observation] = [:]
    /// The `books` table, in insertion order (SQLite's rowid order; the library sorts its reads).
    var books: [BookRow] = []
    /// The `bookmarks` table, in insertion order; `nextBookmarkId` its AUTOINCREMENT.
    var bookmarks: [Bookmark] = []
    var nextBookmarkId: Int64 = 1
    /// The `saved_words` table, in insertion order; `nextWordId` its AUTOINCREMENT.
    var words: [SavedWord] = []
    var nextWordId: Int64 = 1
    /// The `reading_sessions` table, in insertion order; `nextSessionId` its AUTOINCREMENT.
    var sessions: [ReadingSession] = []
    var nextSessionId: Int64 = 1

    /// The foreign keys are checked (a database a test made and shares between adapters).
    let checksRelations: Bool

    /// The time every save, touch, removal and bookmark is stamped with (epoch ms).
    let now: @Sendable () -> Int64

    /// A database whose adapters keep the relations between their tables (see the type's note).
    /// `now`: the clock of every stamp. By default a clock that moves one millisecond forward on
    /// every read, so every save, touch and removal gets its own time (as Data's `TickingClock`).
    public convenience init(now: (@Sendable () -> Int64)? = nil) {
        self.init(now: now, checksRelations: true)
    }

    /// The database an adapter made alone makes for itself: no relation is checked.
    static func alone() -> InMemoryDatabase { InMemoryDatabase(now: nil, checksRelations: false) }

    init(now: (@Sendable () -> Int64)?, checksRelations: Bool) {
        self.checksRelations = checksRelations
        if let now {
            self.now = now
        } else {
            let ticks = Ticks()
            self.now = { ticks.next() }
        }
    }

    /// Runs `body` under the lock, telling no stream (an adapter's own bookkeeping).
    func locked<T>(_ body: () throws -> T) rethrows -> T {
        try lock.withLock { try body() }
    }

    /// Reads the stored data under the lock.
    func read<T>(_ body: (InMemoryDatabase) throws -> T) rethrows -> T {
        try lock.withLock { try body(self) }
    }

    /// Changes the stored data under the lock, then tells every stream that is not held (under it
    /// too). A body that throws changes nothing a stream is told of.
    func write<T>(_ body: (InMemoryDatabase) throws -> T) rethrows -> T {
        try lock.withLock {
            let result = try body(self)
            dropEnded()
            for observer in observers.values where !observer.held && !observer.ended { observer.deliver() }
            return result
        }
    }

    /// A `books` row with this uri exists (removed or not), compared as SQLite's `=` does: byte for byte.
    func hasBook(_ uri: String) -> Bool { books.contains { sameBytes($0.uri, uri) } }

    /// Deletes the `books` row and what its foreign keys say: `ON DELETE CASCADE` for bookmarks,
    /// `ON DELETE SET NULL` for saved words and reading sessions. Under `write`.
    func deleteBookRow(_ uri: String) {
        let before = books.count
        books.removeAll { sameBytes($0.uri, uri) }
        guard books.count != before else { return }
        bookmarks.removeAll { sameBytes($0.bookUri, uri) }
        for i in words.indices where words[i].bookUri.map({ sameBytes($0, uri) }) == true {
            words[i] = words[i].with(bookUri: nil)
        }
        for i in sessions.indices where sessions[i].bookUri.map({ sameBytes($0, uri) }) == true {
            sessions[i] = sessions[i].with(id: sessions[i].id, bookUri: nil)
        }
    }

    /// A live stream of `fetch`: its value now first (unless `deliverFirst` says not, or it is
    /// `held`), then after every write the new value, never one equal to the last delivered to this
    /// consumer (as Data's `ObservedValues.stream`). Never ends by itself; the consumer stopping ends
    /// its observation and calls `onEnd`. A held stream hears nothing until `release(owner:)`.
    /// `owner` and `tag` name the stream for `hold`, `release` and `observerCount(owner:)`.
    func stream<Value: Equatable & Sendable>(
        owner: AnyObject? = nil, tag: Int = 0, held: Bool = false, deliverFirst: Bool = true,
        onEnd: (@Sendable () -> Void)? = nil,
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
        let observation = Observation(
            owner: owner.map(ObjectIdentifier.init), tag: tag, held: held, deliver: deliver)
        // Never the database lock here (the type's note): the observation is dropped later, under it.
        continuation.onTermination = { _ in
            observation.end()
            onEnd?()
        }
        lock.withLock {
            dropEnded()
            observers[id] = observation
            if deliverFirst && !held { deliver() }
        }
        return stream
    }

    /// The streams of `owner` tagged `tag` hear nothing until `release(owner:)`.
    func hold(owner: AnyObject, tag: Int) {
        lock.withLock {
            dropEnded()
            for observer in observers.values where observer.owner == ObjectIdentifier(owner) && observer.tag == tag {
                observer.held = true
            }
        }
    }

    /// Every held stream of `owner` gets its current value (unless equal to the last it was
    /// delivered) and from then on every change.
    func release(owner: AnyObject) {
        lock.withLock {
            dropEnded()
            for observer in observers.values where observer.owner == ObjectIdentifier(owner) && observer.held {
                observer.held = false
                observer.deliver()
            }
        }
    }

    /// How many streams are being observed (a test can see a consumer's end).
    public var observerCount: Int { lock.withLock { dropEnded(); return observers.count } }

    /// How many streams of `owner` are being observed.
    func observerCount(owner: AnyObject) -> Int {
        lock.withLock {
            dropEnded()
            return observers.values.filter { $0.owner == ObjectIdentifier(owner) }.count
        }
    }

    /// Drops the observations whose consumer has ended. Under the lock.
    private func dropEnded() {
        observers = observers.filter { !$0.value.ended }
    }
}

/// A write refused by a foreign key: a bookmark or a saved word for a book with no row (SQLite's
/// "FOREIGN KEY constraint failed"). Thrown only by adapters over a shared `InMemoryDatabase`.
public struct ForeignKeyFailure: Error, Equatable, CustomStringConvertible {
    public init() {}
    public var description: String { "FOREIGN KEY constraint failed" }
}

/// SQLite's `=` on TEXT with the default BINARY collation: byte for byte (Swift's `==` compares
/// canonically, so NFC and NFD "café" are equal there and two values here).
func sameBytes(_ a: String, _ b: String) -> Bool { a.utf8.elementsEqual(b.utf8) }

/// A count read and written under its own lock.
public final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    public init() {}

    public func add() { lock.withLock { count += 1 } }
    public var value: Int { lock.withLock { count } }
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

extension SavedWord {
    func with(id: Int64) -> SavedWord { copy(id: id, bookUri: bookUri, note: note) }
    func with(bookUri: String?) -> SavedWord { copy(id: id, bookUri: bookUri, note: note) }
    func with(note: String?) -> SavedWord { copy(id: id, bookUri: bookUri, note: note) }

    private func copy(id: Int64, bookUri: String?, note: String?) -> SavedWord {
        SavedWord(
            id: id, word: word, partOfSpeech: partOfSpeech, sourceLang: sourceLang, targetLang: targetLang,
            translation: translation, bookUri: bookUri, bookTitle: bookTitle, chapterIndex: chapterIndex,
            paragraphIndex: paragraphIndex, contextSnippet: contextSnippet, note: note, savedAt: savedAt)
    }
}

extension ReadingSession {
    func with(id: Int64, bookUri: String?) -> ReadingSession {
        ReadingSession(
            id: id, bookUri: bookUri, bookTitle: bookTitle, sourceLang: sourceLang, startedAt: startedAt,
            endedAt: endedAt, durationSeconds: durationSeconds, paragraphsRead: paragraphsRead)
    }
}

import Foundation
import MirrolitCore

/// One call log shared between fakes, so a test sees the order across them (Kotlin: `log`).
public final class CallLog: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []

    public init() {}

    public func add(_ entry: String) { lock.withLock { recorded.append(entry) } }
    public var entries: [String] { lock.withLock { recorded } }
}

/// The library in memory, following `BookLibraryRepositoryImpl`'s rules (its contract suite in
/// Data's tests runs both):
/// - the library is every row that is not Removed, most recently opened first (`lastOpenedAt DESC`);
///   a save and a touch stamp the database's clock, so a saved or touched book moves to the top;
/// - a save updates the row in place: with no cover given, the stored cover is kept while its file
///   is there and the book is not Removed; a save brings a Removed book back;
/// - `removeBook` hides a library book (its row stays, `stored` still finds it); `deleteBook`
///   deletes the row, removed or not (and, over a shared `InMemoryDatabase`, its bookmarks; its saved
///   words and reading sessions keep no book);
/// - `getAllBooks` is live, never ends by itself and never delivers a list equal to the last one it
///   delivered.
///
/// Not modelled: a cover outside the files folder (the real one stores none; here it is kept as
/// given); a row whose content key differs from its uri (`stored` reports `contentKey: uri`); a failed
/// read's report and pause (see `failRead`); cancellation unless `cancellable`; the
/// `notes` cascade (no Core port holds notes).
///
/// Test switches: with `saveGate` a save waits for the gate; with `listsSaves` off a save changes
/// nothing (Kotlin's `GatedLibrary`: the test puts the book itself); with `quietUntilPut` a stream
/// made before the first write delivers nothing until a write (a database still opening). With
/// `log`, a delete appends `"row <uri>"`, a remove `"hide <uri>"`, a save `"save <uri>"`.
public final class FakeBookLibraryRepository: BookLibraryRepository, @unchecked Sendable {
    private let lock = NSLock()
    private let database: InMemoryDatabase
    private let log: CallLog?
    private var quiet: Bool

    public let saveGate: Gate?
    public let listsSaves: Bool

    /// `database`: the stored data this library shares with other adapters made over it (by default
    /// its own, which checks no relation).
    public init(
        database: InMemoryDatabase? = nil, log: CallLog? = nil,
        saveGate: Gate? = nil, listsSaves: Bool = true, quietUntilPut: Bool = false,
        failDelete: (any Error)? = nil, failTouch: (any Error)? = nil
    ) {
        self.database = database ?? .alone()
        self.log = log
        self.saveGate = saveGate
        self.listsSaves = listsSaves
        quiet = quietUntilPut
        _failDelete = failDelete
        _failTouch = failTouch
    }

    private var _failDelete: (any Error)?
    private var _failSave: (any Error)?
    private var _failExists: (any Error)?
    private var _failRead: (any Error)?
    private var _failTouch: (any Error)?
    private var _cancellable = false
    private var _beforeCount: @Sendable () async -> Void = {}
    private var _touched: [String] = []

    /// Thrown by `removeBook` and `deleteBook` before they change anything.
    public var failDelete: (any Error)? {
        get { lock.withLock { _failDelete } }
        set { lock.withLock { _failDelete = newValue } }
    }

    /// Thrown by `saveBook` before it changes anything.
    public var failSave: (any Error)? {
        get { lock.withLock { _failSave } }
        set { lock.withLock { _failSave = newValue } }
    }

    /// Thrown by `exists`.
    public var failExists: (any Error)? {
        get { lock.withLock { _failExists } }
        set { lock.withLock { _failExists = newValue } }
    }

    /// Thrown by `touchBook` after it records the call; the touch changes nothing (as a failed write).
    public var failTouch: (any Error)? {
        get { lock.withLock { _failTouch } }
        set { lock.withLock { _failTouch = newValue } }
    }

    /// A database that cannot be read: `allBooks` throws it, and a new `getAllBooks` stream delivers
    /// nothing until the next write (it waits, as Data's observes again; no stream ends by itself).
    public var failRead: (any Error)? {
        get { lock.withLock { _failRead } }
        set { lock.withLock { _failRead = newValue } }
    }

    /// Every async access throws `CancellationError` in a cancelled task, as GRDB's do.
    public var cancellable: Bool {
        get { lock.withLock { _cancellable } }
        set { lock.withLock { _cancellable = newValue } }
    }

    /// Runs at the start of every `bookCount`: a test can hold a count here.
    public var beforeCount: @Sendable () async -> Void {
        get { lock.withLock { _beforeCount } }
        set { lock.withLock { _beforeCount = newValue } }
    }

    /// Books `touchBook` was called for, in order (a failed touch included).
    public var touched: [String] { lock.withLock { _touched } }

    /// Books taken out with `removeBook`: kept, hidden.
    public var removed: Set<String> {
        database.read { db in Set(db.books.filter { $0.removedAt != nil }.map(\.uri)) }
    }

    /// The library as `getAllBooks` shows it now.
    public var books: [LibraryBook] { database.read(Self.library) }

    /// How many of this library's `getAllBooks` streams are being observed.
    public var observerCount: Int { database.observerCount(owner: self) }

    private func checkCancellation() throws {
        if cancellable { try Task.checkCancellation() }
    }

    /// The library: every row that is not Removed, most recently opened first. Rows with the same
    /// time keep their insertion order (SQLite leaves it unspecified; scenarios never rely on it).
    private static func library(_ db: InMemoryDatabase) -> [LibraryBook] {
        db.books.enumerated()
            .filter { $0.element.removedAt == nil }
            .sorted { $0.element.lastOpenedAt != $1.element.lastOpenedAt
                ? $0.element.lastOpenedAt > $1.element.lastOpenedAt : $0.offset < $1.offset }
            .map { row in
                let r = row.element
                return LibraryBook(
                    uri: r.uri, title: r.title, author: r.author, coverPath: r.coverPath,
                    lastOpenedAt: r.lastOpenedAt, chapterCount: r.chapterCount, synopsis: r.synopsis)
            }
    }

    /// The save's upsert (`INSERT … ON CONFLICT(uri) DO UPDATE`): the row updated in place.
    private func upsert(
        uri: String, title: String, author: String, coverPath: String?, chapterCount: Int, synopsis: String?
    ) {
        database.write { db in
            // Under the database lock, with the write: a stream registering now either sees the
            // switch cleared (and gets its first list) or is told of this write.
            lock.withLock { quiet = false }
            let timestamp = db.now()
            let index = db.books.firstIndex { $0.uri == uri }
            // None given: keep the stored one while its file is there; a Removed book's is dead.
            let cover = coverPath ?? index.flatMap { i -> String? in
                let stored = db.books[i]
                guard stored.removedAt == nil, let path = stored.coverPath, isFile(path) else { return nil }
                return path
            }
            let row = InMemoryDatabase.BookRow(
                uri: uri, title: title, author: author, coverPath: cover, lastOpenedAt: timestamp,
                chapterCount: chapterCount, synopsis: synopsis, removedAt: nil)
            if let index { db.books[index] = row } else { db.books.append(row) }
        }
    }

    /// A book in the library, saved now (what `saveBook` of such a book does).
    public func put(_ uri: String, title: String = "T", author: String = "A", chapterCount: Int = 10) {
        upsert(uri: uri, title: title, author: author, coverPath: nil, chapterCount: chapterCount, synopsis: nil)
    }

    /// Whether to deliver a first list is decided under the database lock, in the section that
    /// registers the stream (a first `put` on another thread cannot fall between the two).
    public func getAllBooks() -> AsyncStream<[LibraryBook]> {
        database.locked {
            let deliverFirst = lock.withLock { !quiet && _failRead == nil }
            return database.stream(owner: self, deliverFirst: deliverFirst, Self.library)
        }
    }

    public func allBooks() async throws -> [LibraryBook] {
        try checkCancellation()
        if let failRead { throw failRead }
        return books
    }

    public func saveBook(_ book: Book) async throws {
        try checkCancellation()
        await saveGate?.wait()
        if let failSave { throw failSave }
        guard listsSaves else { return }
        log?.add("save \(book.filePath)")
        upsert(
            uri: book.filePath, title: book.title, author: book.author, coverPath: book.coverPath,
            chapterCount: book.chapters.count, synopsis: book.synopsis)
    }

    // Not filtered: a touch changes nothing a library read can see on a removed row.
    public func touchBook(_ uri: String) async throws {
        try checkCancellation()
        lock.withLock { _touched.append(uri) }
        if let failTouch { throw failTouch }
        database.write { db in
            let timestamp = db.now()
            if let i = db.books.firstIndex(where: { $0.uri == uri }) { db.books[i].lastOpenedAt = timestamp }
        }
    }

    /// Hides the book and keeps its row.
    public func removeBook(_ uri: String) async throws {
        try checkCancellation()
        if let failDelete { throw failDelete }
        log?.add("hide \(uri)")
        database.write { db in
            let timestamp = db.now()
            if let i = db.books.firstIndex(where: { $0.uri == uri && $0.removedAt == nil }) {
                db.books[i].removedAt = timestamp
            }
        }
    }

    /// Deletes the row, removed or not; over a shared database its bookmarks go with it and its saved
    /// words and reading sessions keep no book (the schema's foreign keys).
    public func deleteBook(_ uri: String) async throws {
        try checkCancellation()
        if let failDelete { throw failDelete }
        log?.add("row \(uri)")
        database.write { db in db.deleteBookRow(uri) }
    }

    public func bookCount() async throws -> Int {
        try checkCancellation()
        await beforeCount()
        return database.read { db in db.books.filter { $0.removedAt == nil }.count }
    }

    public func exists(_ uri: String) async throws -> Bool {
        try checkCancellation()
        if let failExists { throw failExists }
        return database.read { db in db.books.contains { $0.uri == uri && $0.removedAt == nil } }
    }

    public func stored(_ uri: String) async throws -> StoredBook? {
        try checkCancellation()
        return database.read { db in
            db.books.first { $0.uri == uri }
                .map { StoredBook(uri: $0.uri, contentKey: $0.uri, removed: $0.removedAt != nil) }
        }
    }
}

/// Android's `File.isFile`: there, and not a folder.
private func isFile(_ path: String) -> Bool {
    var isDirectory: ObjCBool = false
    return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && !isDirectory.boolValue
}

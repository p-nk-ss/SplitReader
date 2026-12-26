import Foundation
import MirrolitCore

/// The saved vocabulary in memory, following `SavedWordRepositoryImpl`'s rules (its contract suite in
/// Data's tests runs both):
/// - `insertIfAbsent` writes unless a row with the same `word` and `sourceLang` exists, compared byte
///   for byte as SQLite's `=` does (NFC and NFD "café" are two words), giving the row the next id;
/// - lists are ordered by savedAt DESC, id DESC; `observeByLang` compares the code byte for byte;
/// - `search` is a literal prefix match on the word or the translation (`%`, `_` and `\` are plain
///   characters), case-insensitive for ASCII letters only (SQLite's `LIKE … ESCAPE`), the query used
///   as given;
/// - `updateNote` and `delete` of a missing row change nothing and do not throw;
/// - over a shared `InMemoryDatabase`, a word for a book with no row is refused (`ForeignKeyFailure`;
///   none written) and a deleted book leaves its words with no book. Made alone, no book is checked.
/// - Every stream gets the current list first, then each change that alters its list, never one
///   equal to the last it was sent, and never ends by itself (as Data's).
///
/// Not modelled: a failed read's report and pause.
///
/// Test switches: every call is recorded in `calls` in order when it arrives, before the gate. With
/// `writeGate`, a write waits for it; with `writeFailure`, a write throws it and changes nothing; with
/// `failInsert`, `insertIfAbsent` alone throws it (counted in `insertCalls` first). With `deferStreams`
/// on when a stream is made, it yields nothing until `flush()`; `hold(callAt:)` holds one stream.
public final class FakeSavedWordRepository: SavedWordRepository, @unchecked Sendable {
    public enum Call: Equatable, Sendable {
        case observeAll
        case observeByLang(String)
        case search(String)
        case insert(word: String, sourceLang: String)
        case updateNote(Int64, String)
        case delete(Int64)
    }

    private enum Filter {
        case all
        case lang(String)
        case search(String)
    }

    private let database: InMemoryDatabase
    private let ends = Counter()
    // Touched only under the database's lock.
    private var recorded: [Call] = []
    private var gate: Gate?
    private var failure: (any Error)?
    private var insertFailure: (any Error)?
    private var inserts = 0
    private var deferring = false
    private var heldIndices: Set<Int> = []

    /// `database`: the stored data this repository shares with other adapters made over it (by
    /// default its own, which checks no book).
    public init(database: InMemoryDatabase? = nil) {
        self.database = database ?? .alone()
    }

    public var calls: [Call] { database.locked { recorded } }
    public var writeGate: Gate? {
        get { database.locked { gate } }
        set { database.locked { gate = newValue } }
    }
    public var writeFailure: (any Error)? {
        get { database.locked { failure } }
        set { database.locked { failure = newValue } }
    }
    /// Thrown by `insertIfAbsent` before anything changes.
    public var failInsert: (any Error)? {
        get { database.locked { insertFailure } }
        set { database.locked { insertFailure = newValue } }
    }
    /// How many times `insertIfAbsent` was called.
    public var insertCalls: Int { database.locked { inserts } }
    /// Streams made while this is on yield nothing until `flush()`.
    public var deferStreams: Bool {
        get { database.locked { deferring } }
        set { database.locked { deferring = newValue } }
    }
    /// Every row, in insertion order.
    public var stored: [SavedWord] { database.read { $0.words } }
    /// Every row, in insertion order (the same as `stored`).
    public var inserted: [SavedWord] { stored }
    /// How many streams have ended (their consumer stopped).
    public var streamsTerminated: Int { ends.value }

    /// Puts `words` in place of what is stored (their ids kept, no book checked) and tells every stream.
    public func seed(_ words: [SavedWord]) {
        database.write { db in
            db.words = words
            db.nextWordId = (words.map(\.id).max() ?? 0) + 1
        }
    }

    /// The stream asked for with the call at `index` of `calls` (0 = the first) yields nothing until
    /// `flush()`: the one made then is held from the start; one already made stops hearing of changes.
    public func hold(callAt index: Int) {
        database.locked {
            heldIndices.insert(index)
            database.hold(owner: self, tag: index)
        }
    }

    /// Sends every held stream its current list (unless equal to the last it was sent); from then on
    /// it gets every change.
    public func flush() { database.release(owner: self) }

    public func observeAll() -> AsyncStream<[SavedWord]> { stream(.observeAll, .all) }

    public func observeByLang(_ code: String) -> AsyncStream<[SavedWord]> {
        stream(.observeByLang(code), .lang(code))
    }

    public func search(_ query: String) -> AsyncStream<[SavedWord]> { stream(.search(query), .search(query)) }

    public func insertIfAbsent(_ word: SavedWord) async throws -> Bool {
        let gate = database.locked { () -> Gate? in
            recorded.append(.insert(word: word.word, sourceLang: word.sourceLang))
            inserts += 1
            return self.gate
        }
        if let gate { await gate.wait() }
        return try database.write { db in
            if let insertFailure { throw insertFailure }
            if let failure { throw failure }
            guard !db.words.contains(where: {
                sameBytes($0.word, word.word) && sameBytes($0.sourceLang, word.sourceLang)
            }) else { return false }
            if db.checksRelations, let uri = word.bookUri, !db.hasBook(uri) { throw ForeignKeyFailure() }
            db.words.append(word.with(id: db.nextWordId))
            db.nextWordId += 1
            return true
        }
    }

    public func updateNote(id: Int64, note: String) async throws {
        try await write(.updateNote(id, note)) { db in
            if let i = db.words.firstIndex(where: { $0.id == id }) { db.words[i] = db.words[i].with(note: note) }
        }
    }

    public func delete(id: Int64) async throws {
        try await write(.delete(id)) { db in db.words.removeAll { $0.id == id } }
    }

    private func stream(_ call: Call, _ filter: Filter) -> AsyncStream<[SavedWord]> {
        database.locked {
            let index = recorded.count
            recorded.append(call)
            let held = deferring || heldIndices.contains(index)
            let ends = ends
            return database.stream(owner: self, tag: index, held: held, onEnd: { ends.add() }) { db in
                Self.list(db.words, filter)
            }
        }
    }

    /// Records `call`, waits at the gate, throws the failure or applies `change`.
    private func write(_ call: Call, _ change: (InMemoryDatabase) -> Void) async throws {
        let gate = database.locked { () -> Gate? in
            recorded.append(call)
            return self.gate
        }
        if let gate { await gate.wait() }
        try database.write { db in
            if let failure { throw failure }
            change(db)
        }
    }

    /// The rows `filter` keeps, savedAt DESC, id DESC (Data's order).
    private static func list(_ rows: [SavedWord], _ filter: Filter) -> [SavedWord] {
        rows.filter { word in
            switch filter {
            case .all: true
            case let .lang(code): sameBytes(word.sourceLang, code)
            case let .search(query): hasASCIIInsensitivePrefix(word.word, query)
                || hasASCIIInsensitivePrefix(word.translation, query)
            }
        }
        .sorted { ($0.savedAt, $0.id) > ($1.savedAt, $1.id) }
    }

    /// SQLite `LIKE 'query%'` with the wildcards escaped: a literal prefix, ASCII letters folded.
    private static func hasASCIIInsensitivePrefix(_ text: String, _ prefix: String) -> Bool {
        let fold = { (scalar: Unicode.Scalar) -> UInt32 in
            (65...90).contains(scalar.value) ? scalar.value + 32 : scalar.value
        }
        let text = Array(text.unicodeScalars), prefix = Array(prefix.unicodeScalars)
        guard prefix.count <= text.count else { return false }
        return zip(text, prefix).allSatisfy { fold($0) == fold($1) }
    }
}

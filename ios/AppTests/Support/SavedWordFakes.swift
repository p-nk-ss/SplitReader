import Foundation
import MirrolitCore
@testable import Mirrolit

/// A Gregorian calendar in UTC: the Words tests' injected calendar.
let utcCalendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
}()

/// An in-memory `SavedWordRepository` (after Data's `SavedWordRepositoryImpl`): `insertIfAbsent`
/// writes unless a row with the same `word` and `sourceLang` exists, giving the row the next id;
/// lists are ordered by savedAt DESC, id DESC; `search` is a literal prefix match on the word or the
/// translation, case-insensitive for ASCII only (SQLite `LIKE`), with the query used as given.
///
/// Every call is recorded in order when it arrives, before the gate. With `writeGate`, a write waits
/// for it; with `writeFailure`, a write throws it and changes nothing. A stream gets the current
/// list first, then each change that alters its list (Data's `removeDuplicates`: a write that changes
/// nothing, or nothing a stream lists, sends that stream nothing); with `deferStreams` on when it is
/// made, it yields nothing until `flush()`, which sends each held stream its current list and lets it
/// run on as any other.
final class FakeSavedWordRepository: SavedWordRepository, @unchecked Sendable {
    enum Call: Equatable {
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

    private struct Subscriber {
        let filter: Filter
        /// Its place in `calls` (0 for the first stream asked for).
        let index: Int
        let continuation: AsyncStream<[SavedWord]>.Continuation
        var held: Bool
        /// The list it was sent last.
        var last: [SavedWord]?
    }

    private let lock = NSLock()
    private var rows: [SavedWord] = []
    private var recorded: [Call] = []
    private var nextId: Int64 = 1
    private var subscribers: [UUID: Subscriber] = [:]
    private var terminated = 0
    private var gate: Gate?
    private var failure: (any Error)?
    private var deferring = false
    private var endingAtOnce: (Call) -> Bool = { _ in false }
    private var heldIndices: Set<Int> = []

    var calls: [Call] { lock.withLock { recorded } }
    var writeGate: Gate? {
        get { lock.withLock { gate } }
        set { lock.withLock { gate = newValue } }
    }
    var writeFailure: (any Error)? {
        get { lock.withLock { failure } }
        set { lock.withLock { failure = newValue } }
    }
    /// Streams made while this is on yield nothing until `flush()`.
    var deferStreams: Bool {
        get { lock.withLock { deferring } }
        set { lock.withLock { deferring = newValue } }
    }
    /// Every row, in insertion order.
    var stored: [SavedWord] { lock.withLock { rows } }
    /// How many streams have ended (cancelled or finished).
    var streamsTerminated: Int { lock.withLock { terminated } }

    /// Puts `words` in place of what is stored (their ids kept) and tells every stream.
    func seed(_ words: [SavedWord]) {
        lock.withLock {
            rows = words
            nextId = (words.map(\.id).max() ?? 0) + 1
        }
        publish()
    }

    /// Streams made while this is on end at once, before any list (a database that cannot be read).
    var endsAtOnce: Bool {
        get { false }
        set { endsAtOnceWhen = { _ in newValue } }
    }

    /// Streams asked for with a call this returns true for end at once, before any list.
    var endsAtOnceWhen: (Call) -> Bool {
        get { lock.withLock { endingAtOnce } }
        set { lock.withLock { endingAtOnce = newValue } }
    }

    /// The stream asked for with the call at `index` of `calls` (0 = the first) yields nothing until
    /// `flush()`: the one made then is held from the start; one already made stops hearing of changes.
    func hold(callAt index: Int) {
        lock.withLock {
            heldIndices.insert(index)
            for (id, subscriber) in subscribers where subscriber.index == index {
                subscribers[id]?.held = true
            }
        }
    }

    /// Ends every stream now, as a read failure ends an observation; with `where`, only the streams
    /// asked for with a call it returns true for (their place in `calls` given too).
    func endStreams(where condition: ((Call, Int) -> Bool)? = nil) {
        let continuations = lock.withLock {
            subscribers.values
                .filter { condition?(recorded[$0.index], $0.index) ?? true }
                .map(\.continuation)
        }
        continuations.forEach { $0.finish() }
    }

    /// Sends every held stream its current list; from then on it gets every change.
    func flush() {
        let updates = lock.withLock { () -> [(AsyncStream<[SavedWord]>.Continuation, [SavedWord])] in
            var updates: [(AsyncStream<[SavedWord]>.Continuation, [SavedWord])] = []
            for (id, subscriber) in subscribers where subscriber.held {
                let current = list(subscriber.filter)
                subscribers[id]?.held = false
                subscribers[id]?.last = current
                updates.append((subscriber.continuation, current))
            }
            return updates
        }
        updates.forEach { $0.0.yield($0.1) }
    }

    func observeAll() -> AsyncStream<[SavedWord]> { stream(.observeAll, .all) }

    func observeByLang(_ code: String) -> AsyncStream<[SavedWord]> { stream(.observeByLang(code), .lang(code)) }

    func search(_ query: String) -> AsyncStream<[SavedWord]> { stream(.search(query), .search(query)) }

    func insertIfAbsent(_ word: SavedWord) async throws -> Bool {
        try await write(.insert(word: word.word, sourceLang: word.sourceLang)) {
            guard !rows.contains(where: { $0.word == word.word && $0.sourceLang == word.sourceLang }) else {
                return false
            }
            rows.append(word.with(id: nextId, note: word.note))
            nextId += 1
            return true
        }
    }

    func updateNote(id: Int64, note: String) async throws {
        try await write(.updateNote(id, note)) {
            guard let i = rows.firstIndex(where: { $0.id == id }) else { return false }
            rows[i] = rows[i].with(id: id, note: note)
            return true
        }
    }

    func delete(id: Int64) async throws {
        try await write(.delete(id)) {
            let before = rows.count
            rows.removeAll { $0.id == id }
            return rows.count != before
        }
    }

    private func stream(_ call: Call, _ filter: Filter) -> AsyncStream<[SavedWord]> {
        let (stream, continuation) = AsyncStream.makeStream(of: [SavedWord].self)
        let id = UUID()
        continuation.onTermination = { [weak self] _ in
            guard let self else { return }
            lock.withLock {
                subscribers[id] = nil
                terminated += 1
            }
        }
        let (current, endNow) = lock.withLock { () -> ([SavedWord]?, Bool) in
            let index = recorded.count
            recorded.append(call)
            if endingAtOnce(call) { return (nil, true) }
            let held = deferring || heldIndices.contains(index)
            let current = held ? nil : list(filter)
            subscribers[id] = Subscriber(
                filter: filter, index: index, continuation: continuation, held: held, last: current)
            return (current, false)
        }
        if endNow {
            continuation.finish()
            return stream
        }
        if let current { continuation.yield(current) }
        return stream
    }

    /// Records `call`, waits at the gate, throws the failure or applies `change` (true: something
    /// changed, and the streams hear of it; false: they hear nothing, as the real observation drops
    /// an unchanged list with `removeDuplicates`).
    @discardableResult
    private func write(_ call: Call, _ change: () -> Bool) async throws -> Bool {
        let gate = lock.withLock { () -> Gate? in
            recorded.append(call)
            return self.gate
        }
        if let gate { await gate.wait() }
        let changed = try lock.withLock { () -> Bool in
            if let failure { throw failure }
            return change()
        }
        if changed { publish() }
        return changed
    }

    /// The rows `filter` keeps, savedAt DESC, id DESC (Data's order). Called under the lock.
    private func list(_ filter: Filter) -> [SavedWord] {
        rows.filter { word in
            switch filter {
            case .all: true
            case let .lang(code): word.sourceLang == code
            case let .search(query): Self.hasASCIIInsensitivePrefix(word.word, query)
                || Self.hasASCIIInsensitivePrefix(word.translation, query)
            }
        }
        .sorted { ($0.savedAt, $0.id) > ($1.savedAt, $1.id) }
    }

    /// Sends each stream that is not held its list, when it differs from the one it was sent last.
    private func publish() {
        let updates = lock.withLock { () -> [(AsyncStream<[SavedWord]>.Continuation, [SavedWord])] in
            var updates: [(AsyncStream<[SavedWord]>.Continuation, [SavedWord])] = []
            for (id, subscriber) in subscribers where !subscriber.held {
                let current = list(subscriber.filter)
                guard current != subscriber.last else { continue }
                subscribers[id]?.last = current
                updates.append((subscriber.continuation, current))
            }
            return updates
        }
        updates.forEach { $0.0.yield($0.1) }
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

private extension SavedWord {
    func with(id: Int64, note: String?) -> SavedWord {
        SavedWord(
            id: id, word: word, partOfSpeech: partOfSpeech, sourceLang: sourceLang, targetLang: targetLang,
            translation: translation, bookUri: bookUri, bookTitle: bookTitle, chapterIndex: chapterIndex,
            paragraphIndex: paragraphIndex, contextSnippet: contextSnippet, note: note, savedAt: savedAt)
    }
}

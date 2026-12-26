import Foundation
import MirrolitCore

/// The bookmarks in memory, following `BookmarkRepositoryImpl`'s rules (its contract suite in Data's
/// tests runs both):
/// - `add` inserts only when no bookmark of that book is at those coordinates, with the next id and
///   `createdAt` the database's clock; `remove` deletes every one there (none is not an error);
/// - `observeForBook` lists the book's bookmarks by chapter, then paragraph: the current list first,
///   then each change to that list (a write to another book sends nothing), never one equal to the
///   last it was sent; it never ends by itself (as Data's);
/// - over a shared `InMemoryDatabase`, a bookmark for a book with no row is refused
///   (`ForeignKeyFailure`; none written) and deleting a book deletes its bookmarks. Made alone, no
///   book is checked.
///
/// Not modelled: a failed read's report and pause.
///
/// Test switches: every call is recorded in `calls` in order when it arrives, before the gate. With
/// `writeGate`, a write waits for it; with `writeFailure`, a write throws it and changes nothing.
public final class FakeBookmarkRepository: BookmarkRepository, @unchecked Sendable {
    public enum Call: Equatable, Sendable {
        case add(String, Int, Int)
        case remove(String, Int, Int)
    }

    private let database: InMemoryDatabase
    private let ends = Counter()
    // Touched only under the database's lock.
    private var recorded: [Call] = []
    private var gate: Gate?
    private var failure: (any Error)?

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
    /// Every stored bookmark of every book, in insertion order.
    public var stored: [Bookmark] { database.read { $0.bookmarks } }
    /// How many streams have ended (their consumer stopped).
    public var streamsTerminated: Int { ends.value }

    /// Puts `bookmarks` in place of what is stored (their ids kept, no book checked) and tells every stream.
    public func seed(_ bookmarks: [Bookmark]) {
        database.write { db in
            db.bookmarks = bookmarks
            db.nextBookmarkId = (bookmarks.map(\.id).max() ?? 0) + 1
        }
    }

    public func observeForBook(_ uri: String) -> AsyncStream<[Bookmark]> {
        let ends = ends
        return database.stream(owner: self, onEnd: { ends.add() }) { db in
            db.bookmarks.filter { sameBytes($0.bookUri, uri) }
                .sorted { ($0.chapterIndex, $0.paragraphIndex) < ($1.chapterIndex, $1.paragraphIndex) }
        }
    }

    public func add(_ bookUri: String, chapterIndex: Int, paragraphIndex: Int) async throws {
        try await write(.add(bookUri, chapterIndex, paragraphIndex)) { db in
            guard !db.bookmarks.contains(where: {
                sameBytes($0.bookUri, bookUri) && $0.chapterIndex == chapterIndex && $0.paragraphIndex == paragraphIndex
            }) else { return }
            if db.checksRelations && !db.hasBook(bookUri) { throw ForeignKeyFailure() }
            db.bookmarks.append(Bookmark(
                id: db.nextBookmarkId, bookUri: bookUri, chapterIndex: chapterIndex, paragraphIndex: paragraphIndex,
                label: nil, createdAt: db.now()))
            db.nextBookmarkId += 1
        }
    }

    public func remove(_ bookUri: String, chapterIndex: Int, paragraphIndex: Int) async throws {
        try await write(.remove(bookUri, chapterIndex, paragraphIndex)) { db in
            db.bookmarks.removeAll {
                sameBytes($0.bookUri, bookUri) && $0.chapterIndex == chapterIndex && $0.paragraphIndex == paragraphIndex
            }
        }
    }

    private func write(_ call: Call, _ change: (InMemoryDatabase) throws -> Void) async throws {
        let gate = database.locked { () -> Gate? in
            recorded.append(call)
            return self.gate
        }
        if let gate { await gate.wait() }
        try database.write { db in
            if let failure { throw failure }
            try change(db)
        }
    }
}

import Foundation
import MirrolitCore
import MirrolitCoreTestSupport
import Testing
@testable import MirrolitData

/// The adapters of `SavedWordRepository`, `ReadingSessionRepository` and `BookmarkRepository` a
/// contract scenario runs on.
///
/// - `.real`: `SavedWordRepositoryImpl`, `ReadingSessionRepositoryImpl`, `BookmarkRepositoryImpl` and
///   `BookLibraryRepositoryImpl` on one in-memory GRDB database (the production schema, foreign keys
///   on); every stream's pause is a `PauseRecorder` (never the real sleep); the bookmarks' and the
///   library's clocks tick one millisecond per stamp.
/// - `.inMemory` made `.alone`: each fake made by itself (`FakeSavedWordRepository()` …), as most
///   Core and app tests make them: no book row exists or is needed. `addBook` does nothing.
/// - `.inMemory` made `.shared`: the three fakes and `FakeBookLibraryRepository` over one
///   `InMemoryDatabase()`, which keeps the relations between them. Only the relation scenarios
///   (`RelationsContractTests`) need it.
private struct Ports {
    let library: (any BookLibraryRepository)?
    let words: any SavedWordRepository
    let sessions: any ReadingSessionRepository
    let bookmarks: any BookmarkRepository

    /// Saves a book row for `uri` (the real adapters' foreign keys need one); nothing for `.alone`.
    func addBook(_ uri: String) async throws {
        try await library?.saveBook(libraryBook(uri))
    }
}

private enum Construction { case alone, shared }

private func withPorts(
    _ adapter: PortAdapter, _ construction: Construction, _ body: (Ports) async throws -> Void
) async throws {
    switch (adapter, construction) {
    case (.inMemory, .alone):
        try await body(Ports(
            library: nil, words: FakeSavedWordRepository(), sessions: FakeReadingSessionRepository(),
            bookmarks: FakeBookmarkRepository()))
    case (.inMemory, .shared):
        let database = InMemoryDatabase()
        try await body(Ports(
            library: FakeBookLibraryRepository(database: database),
            words: FakeSavedWordRepository(database: database),
            sessions: FakeReadingSessionRepository(database: database),
            bookmarks: FakeBookmarkRepository(database: database)))
    case (.real, _):
        try await withTempDir { root in
            let fixture = try LibraryFixture(root: root)
            let pauses = PauseRecorder()
            let pause: @Sendable (Duration) async throws -> Void = { try await pauses.pause($0) }
            let clock = TickingClock(start: 5_000)
            try await body(Ports(
                library: fixture.library,
                words: SavedWordRepositoryImpl(database: fixture.database, pause: pause),
                sessions: ReadingSessionRepositoryImpl(database: fixture.database, pause: pause),
                bookmarks: BookmarkRepositoryImpl(database: fixture.database, now: { clock.now() }, pause: pause)))
        }
    }
}

/// A stream's first value: the list now. Bounded.
private func current<T: Sendable>(
    _ stream: AsyncStream<[T]>, sourceLocation: SourceLocation = #_sourceLocation
) async -> [T] {
    let collector = StreamCollector(stream)
    defer { collector.stop() }
    await collector.waitFor(count: 1, sourceLocation: sourceLocation)
    return collector.values.first ?? []
}

private func word(
    _ text: String, lang: String = "en", translation: String = "t", bookUri: String? = nil, savedAt: Int64 = 1
) -> SavedWord {
    SavedWord(
        word: text, sourceLang: lang, targetLang: "ru", translation: translation, bookUri: bookUri,
        bookTitle: "Book", chapterIndex: 0, paragraphIndex: 0, contextSnippet: "ctx", savedAt: savedAt)
}

private func session(_ startedAt: Int64, id: Int64 = 0, bookUri: String? = nil) -> ReadingSession {
    ReadingSession(
        id: id, bookUri: bookUri, bookTitle: "T", sourceLang: "en", startedAt: startedAt,
        endedAt: startedAt + 60_000, durationSeconds: 60, paragraphsRead: 3)
}

/// Every stream's lists, as a consumer that subscribed while writes ran on another task saw them:
/// each list must be longer than the one before (the writes only add), and the last the full list.
/// A first list yielded after a later one (the race fixed for the App's sessions fake in 31a80fa)
/// shows as a shorter list after a longer one.
private func expectGrowing(
    _ collectors: [StreamCollector<Int>], to total: Int, sourceLocation: SourceLocation = #_sourceLocation
) async {
    for collector in collectors {
        await waitUntil(sourceLocation: sourceLocation) { collector.values.last == total }
        let counts = collector.values
        #expect(zip(counts, counts.dropFirst()).allSatisfy { $0 < $1 }, "lists out of order: \(counts)",
                sourceLocation: sourceLocation)
    }
    collectors.forEach { $0.stop() }
}

/// Subscribes `consumers` times (each from its own task) while `writes` writes run one after another
/// on another task, collecting each list's length.
private func subscribeDuringWrites(
    consumers: Int, writes: Int,
    stream: @escaping @Sendable () -> AsyncStream<Int>,
    write: @escaping @Sendable (Int) async throws -> Void
) async throws -> [StreamCollector<Int>] {
    let writer = Task.detached { for i in 0..<writes { try await write(i) } }
    let collectors = await withTaskGroup(of: StreamCollector<Int>.self) { group in
        for _ in 0..<consumers {
            group.addTask { StreamCollector(stream()) }
        }
        var made: [StreamCollector<Int>] = []
        for await collector in group { made.append(collector) }
        return made
    }
    try await writer.value
    return collectors
}

private extension AsyncStream where Element: Collection, Element: Sendable {
    /// The lengths of the lists.
    var counts: AsyncStream<Int> {
        let (out, continuation) = AsyncStream<Int>.makeStream()
        let task = Task { for await list in self { continuation.yield(list.count) }; continuation.finish() }
        continuation.onTermination = { _ in task.cancel() }
        return out
    }
}

/// The streams' common rules for the three ports: live, never an equal list twice, and a first list
/// no later list overtakes, with consumers subscribing while writes run. Made `.alone` in memory.
struct StoredListStreamContractTests {
    @Test("a consumer subscribing while words, sessions and bookmarks are written sees every list in write order", arguments: PortAdapter.allCases)
    func firstListNeverOvertaken(_ adapter: PortAdapter) async throws {
        try await withPorts(adapter, .alone) { (p: Ports) async throws in
            try await p.addBook("b")
            let (words, sessions, bookmarks) = (p.words, p.sessions, p.bookmarks)
            let n = 40

            let wordStreams = try await subscribeDuringWrites(
                consumers: 20, writes: n, stream: { words.observeAll().counts },
                write: { i in _ = try await words.insertIfAbsent(word("w\(i)", savedAt: Int64(i))) })
            await expectGrowing(wordStreams, to: n)

            let sessionStreams = try await subscribeDuringWrites(
                consumers: 20, writes: n, stream: { sessions.observeSessions(since: 0).counts },
                write: { i in try await sessions.record(session(Int64(i))) })
            await expectGrowing(sessionStreams, to: n)

            let bookmarkStreams = try await subscribeDuringWrites(
                consumers: 20, writes: n, stream: { bookmarks.observeForBook("b").counts },
                write: { i in try await bookmarks.add("b", chapterIndex: 0, paragraphIndex: i) })
            await expectGrowing(bookmarkStreams, to: n)
        }
    }
}

/// `SavedWordRepository`'s rules, run against `FakeSavedWordRepository` (made alone) and
/// `SavedWordRepositoryImpl`. Not run: a failed read's report and pause (the fake does not model it).
struct SavedWordContractTests {
    @Test("insertIfAbsent: a duplicate is the same word and source language byte for byte; NFC and NFD are two words", arguments: PortAdapter.allCases)
    func insertIfAbsentByteWise(_ adapter: PortAdapter) async throws {
        try await withPorts(adapter, .alone) { (p: Ports) async throws in
            let nfc = "caf\u{E9}", nfd = "cafe\u{301}"
            #expect(try await p.words.insertIfAbsent(word(nfc, savedAt: 1)) == true)
            #expect(try await p.words.insertIfAbsent(word(nfc, translation: "other", savedAt: 2)) == false)
            #expect(try await p.words.insertIfAbsent(word(nfd, savedAt: 3)) == true, "NFD is another word")
            #expect(try await p.words.insertIfAbsent(word(nfc, lang: "de", savedAt: 4)) == true, "another language")
            #expect(try await p.words.insertIfAbsent(word("Caf\u{E9}", savedAt: 5)) == true, "another case")

            let all = await current(p.words.observeAll())
            #expect(all.map { Array($0.word.unicodeScalars) } == [
                Array("Caf\u{E9}".unicodeScalars), Array(nfc.unicodeScalars), Array(nfd.unicodeScalars),
                Array(nfc.unicodeScalars),
            ])
            #expect(all.map(\.sourceLang) == ["en", "de", "en", "en"])
            #expect(all.map(\.id) == [4, 3, 2, 1], "the next id per row written; savedAt DESC")
        }
    }

    @Test("lists are savedAt DESC, then id DESC; observeByLang keeps one language", arguments: PortAdapter.allCases)
    func order(_ adapter: PortAdapter) async throws {
        try await withPorts(adapter, .alone) { (p: Ports) async throws in
            _ = try await p.words.insertIfAbsent(word("a", savedAt: 5))
            _ = try await p.words.insertIfAbsent(word("b", savedAt: 9))
            _ = try await p.words.insertIfAbsent(word("c", savedAt: 5))
            _ = try await p.words.insertIfAbsent(word("d", lang: "de", savedAt: 7))

            #expect(await current(p.words.observeAll()).map(\.word) == ["b", "d", "c", "a"])
            #expect(await current(p.words.observeByLang("en")).map(\.word) == ["b", "c", "a"])
            #expect(await current(p.words.observeByLang("de")).map(\.word) == ["d"])
            #expect(await current(p.words.observeByLang("EN")).isEmpty)
        }
    }

    @Test("search is a literal prefix of the word or the translation, ASCII letters case-folded only, % and _ plain", arguments: PortAdapter.allCases)
    func search(_ adapter: PortAdapter) async throws {
        try await withPorts(adapter, .alone) { (p: Ports) async throws in
            for (i, text) in ["Hello", "help", "\u{C9}lan", "50%off", "a_b", "axb", "back\\slash"].enumerated() {
                _ = try await p.words.insertIfAbsent(word(text, savedAt: Int64(10 - i)))
            }
            _ = try await p.words.insertIfAbsent(word("zz", translation: "Haus", savedAt: 1))

            func found(_ query: String) async -> Set<String> { Set(await current(p.words.search(query)).map(\.word)) }
            #expect(await found("he") == ["Hello", "help"], "ASCII case folded")
            #expect(await found("HEL") == ["Hello", "help"])
            #expect(await found("ello").isEmpty, "a prefix, not a substring")
            #expect(await found("\u{E9}").isEmpty, "non-ASCII letters are not folded")
            #expect(await found("\u{C9}") == ["\u{C9}lan"])
            #expect(await found("a_") == ["a_b"], "_ is a plain character")
            #expect(await found("%").isEmpty, "% is a plain character")
            #expect(await found("50%") == ["50%off"])
            #expect(await found("back\\") == ["back\\slash"], "\\ is a plain character")
            #expect(await found("hau") == ["zz"], "the translation matches too")
            #expect(await found("") .count == 8, "an empty query matches every word")
        }
    }

    @Test("updateNote changes the note; delete removes the row; a missing row is neither", arguments: PortAdapter.allCases)
    func noteAndDelete(_ adapter: PortAdapter) async throws {
        try await withPorts(adapter, .alone) { (p: Ports) async throws in
            _ = try await p.words.insertIfAbsent(word("a", savedAt: 1))
            _ = try await p.words.insertIfAbsent(word("b", savedAt: 2))
            let stream = StreamCollector(p.words.observeAll())
            defer { stream.stop() }
            await stream.waitFor(count: 1)

            try await p.words.updateNote(id: 1, note: "n")
            await stream.waitFor(count: 2)
            #expect(stream.values.last?.map(\.note) == [nil, "n"])
            #expect(stream.values.last?.map(\.word) == ["b", "a"])

            try await p.words.updateNote(id: 99, note: "x")
            try await p.words.delete(id: 99)
            try await p.words.delete(id: 2)
            await stream.waitFor(count: 3)
            #expect(stream.values.map { $0.map(\.word) } == [["b", "a"], ["b", "a"], ["a"]])
        }
    }

    @Test("a stream is live and never delivers a list equal to the last it delivered", arguments: PortAdapter.allCases)
    func liveWithoutEqualLists(_ adapter: PortAdapter) async throws {
        try await withPorts(adapter, .alone) { (p: Ports) async throws in
            let english = StreamCollector(p.words.observeByLang("en"))
            defer { english.stop() }
            await english.waitFor(count: 1)

            _ = try await p.words.insertIfAbsent(word("d", lang: "de", savedAt: 1))   // not this list
            _ = try await p.words.insertIfAbsent(word("a", savedAt: 2))
            await english.waitFor(count: 2)
            _ = try await p.words.insertIfAbsent(word("a", savedAt: 3))                // a duplicate: no row
            try await p.words.updateNote(id: 1, note: "n")                            // the German word
            _ = try await p.words.insertIfAbsent(word("b", savedAt: 4))
            await english.waitFor(count: 3)

            #expect(english.values.map { $0.map(\.word) } == [[], ["a"], ["b", "a"]])
        }
    }
}

/// `ReadingSessionRepository`'s rules, run against `FakeReadingSessionRepository` (made alone) and
/// `ReadingSessionRepositoryImpl`. Not run: a failed read's report and pause.
struct ReadingSessionContractTests {
    @Test("record stores the session with the next id; the given id is ignored", arguments: PortAdapter.allCases)
    func nextId(_ adapter: PortAdapter) async throws {
        try await withPorts(adapter, .alone) { (p: Ports) async throws in
            try await p.sessions.record(session(100, id: 0))
            try await p.sessions.record(session(200, id: 99))
            try await p.sessions.record(session(300, id: 1))
            #expect(await current(p.sessions.observeSessions(since: 0)).map(\.id) == [1, 2, 3])
        }
    }

    @Test("observeSessions(since:) lists startedAt >= since by startedAt, then id", arguments: PortAdapter.allCases)
    func sinceBound(_ adapter: PortAdapter) async throws {
        try await withPorts(adapter, .alone) { (p: Ports) async throws in
            for start: Int64 in [300, 100, 200, 400, 400] { try await p.sessions.record(session(start)) }
            let listed = await current(p.sessions.observeSessions(since: 200))
            #expect(listed.map(\.startedAt) == [200, 300, 400, 400])
            #expect(listed.map(\.id) == [3, 1, 4, 5])
        }
    }

    @Test("a stream is live and a session outside its window sends it nothing", arguments: PortAdapter.allCases)
    func liveWithoutEqualLists(_ adapter: PortAdapter) async throws {
        try await withPorts(adapter, .alone) { (p: Ports) async throws in
            let stream = StreamCollector(p.sessions.observeSessions(since: 1_000))
            defer { stream.stop() }
            await stream.waitFor(count: 1)

            try await p.sessions.record(session(500))
            try await p.sessions.record(session(1_500))
            await stream.waitFor(count: 2)
            try await p.sessions.record(session(999))
            try await p.sessions.record(session(2_000))
            await stream.waitFor(count: 3)

            #expect(stream.values.map { $0.map(\.startedAt) } == [[], [1_500], [1_500, 2_000]])
        }
    }
}

/// `BookmarkRepository`'s rules, run against `FakeBookmarkRepository` (made alone) and
/// `BookmarkRepositoryImpl`. Not run: a failed read's report and pause.
struct BookmarkContractTests {
    @Test("add inserts only when no bookmark is there, with the next id and a later createdAt; the list is by chapter, then paragraph", arguments: PortAdapter.allCases)
    func addOnlyIfAbsent(_ adapter: PortAdapter) async throws {
        try await withPorts(adapter, .alone) { (p: Ports) async throws in
            try await p.addBook("a")
            try await p.bookmarks.add("a", chapterIndex: 1, paragraphIndex: 2)
            try await p.bookmarks.add("a", chapterIndex: 1, paragraphIndex: 2)
            try await p.bookmarks.add("a", chapterIndex: 0, paragraphIndex: 5)

            let list = await current(p.bookmarks.observeForBook("a"))
            #expect(list.map { [$0.chapterIndex, $0.paragraphIndex] } == [[0, 5], [1, 2]])
            #expect(list.map(\.id) == [2, 1], "a skipped add takes no id")
            #expect(list.allSatisfy { $0.label == nil })
            #expect(list[1].createdAt < list[0].createdAt, "createdAt is the time of the add")
        }
    }

    @Test("remove deletes the bookmark there; none there is not an error", arguments: PortAdapter.allCases)
    func remove(_ adapter: PortAdapter) async throws {
        try await withPorts(adapter, .alone) { (p: Ports) async throws in
            try await p.addBook("a")
            try await p.bookmarks.add("a", chapterIndex: 1, paragraphIndex: 2)
            try await p.bookmarks.add("a", chapterIndex: 0, paragraphIndex: 5)
            try await p.bookmarks.remove("a", chapterIndex: 1, paragraphIndex: 2)
            try await p.bookmarks.remove("a", chapterIndex: 7, paragraphIndex: 7)
            #expect(await current(p.bookmarks.observeForBook("a")).map { [$0.chapterIndex, $0.paragraphIndex] } == [[0, 5]])
        }
    }

    @Test("each book has its own list: another book's write delivers nothing", arguments: PortAdapter.allCases)
    func perBook(_ adapter: PortAdapter) async throws {
        try await withPorts(adapter, .alone) { (p: Ports) async throws in
            try await p.addBook("a")
            try await p.addBook("b")
            let a = StreamCollector(p.bookmarks.observeForBook("a"))
            defer { a.stop() }
            await a.waitFor(count: 1)

            try await p.bookmarks.add("b", chapterIndex: 0, paragraphIndex: 0)
            try await p.bookmarks.remove("b", chapterIndex: 3, paragraphIndex: 3)
            try await p.bookmarks.add("a", chapterIndex: 0, paragraphIndex: 1)
            await a.waitFor(count: 2)
            try await p.bookmarks.add("a", chapterIndex: 0, paragraphIndex: 1)   // already there
            try await p.bookmarks.add("a", chapterIndex: 0, paragraphIndex: 2)
            await a.waitFor(count: 3)

            #expect(a.values.map { $0.map(\.paragraphIndex) } == [[], [1], [1, 2]])
            #expect(await current(p.bookmarks.observeForBook("b")).map(\.bookUri) == ["b"])
        }
    }
}

/// The relations the schema's foreign keys keep between the library and the three ports. In memory
/// they hold only among adapters made over one shared `InMemoryDatabase` (`.shared`); every scenario
/// here needs it. The `notes` cascade is not run: no Core port holds notes.
struct RelationsContractTests {
    @Test("deleting a book deletes its bookmarks and leaves its words and sessions with no book; another book's stay", arguments: PortAdapter.allCases)
    func deleteCascades(_ adapter: PortAdapter) async throws {
        try await withPorts(adapter, .shared) { (p: Ports) async throws in
            let library = try #require(p.library)
            try await p.addBook("a")
            try await p.addBook("b")
            for uri in ["a", "b"] {
                try await p.bookmarks.add(uri, chapterIndex: 0, paragraphIndex: 1)
                _ = try await p.words.insertIfAbsent(word("w" + uri, bookUri: uri))
                try await p.sessions.record(session(uri == "a" ? 1 : 2, bookUri: uri))
            }
            let bookmarksOfA = StreamCollector(p.bookmarks.observeForBook("a"))
            defer { bookmarksOfA.stop() }
            await bookmarksOfA.waitFor(count: 1)

            try await library.deleteBook("a")

            await bookmarksOfA.waitFor(count: 2)
            #expect(bookmarksOfA.values.last?.isEmpty == true, "the stream hears the cascade")
            #expect(await current(p.bookmarks.observeForBook("b")).count == 1)
            let words = await current(p.words.observeAll())
            #expect(Dictionary(uniqueKeysWithValues: words.map { ($0.word, $0.bookUri) }) == ["wa": nil, "wb": "b"])
            #expect(await current(p.sessions.observeSessions(since: 0)).map(\.bookUri) == [nil, "b"])
        }
    }

    @Test("removing a book (not deleting it) keeps its row: its bookmarks stay and new ones are taken", arguments: PortAdapter.allCases)
    func removedBookKeepsItsRow(_ adapter: PortAdapter) async throws {
        try await withPorts(adapter, .shared) { (p: Ports) async throws in
            let library = try #require(p.library)
            try await p.addBook("a")
            try await p.bookmarks.add("a", chapterIndex: 0, paragraphIndex: 1)
            try await library.removeBook("a")

            try await p.bookmarks.add("a", chapterIndex: 0, paragraphIndex: 2)
            #expect(try await p.words.insertIfAbsent(word("w", bookUri: "a")) == true)
            try await p.sessions.record(session(1, bookUri: "a"))
            #expect(await current(p.bookmarks.observeForBook("a")).count == 2)
            #expect(await current(p.sessions.observeSessions(since: 0)).map(\.bookUri) == ["a"])
        }
    }

    @Test("a bookmark or a word for a book with no row is refused and writes nothing", arguments: PortAdapter.allCases)
    func missingBookRefused(_ adapter: PortAdapter) async throws {
        try await withPorts(adapter, .shared) { (p: Ports) async throws in
            try await p.addBook("a")
            await #expect(throws: (any Error).self) { try await p.bookmarks.add("z", chapterIndex: 0, paragraphIndex: 0) }
            await #expect(throws: (any Error).self) { _ = try await p.words.insertIfAbsent(word("w", bookUri: "z")) }
            #expect(await current(p.bookmarks.observeForBook("z")).isEmpty)
            #expect(await current(p.words.observeAll()).isEmpty)

            #expect(try await p.words.insertIfAbsent(word("w", bookUri: nil)) == true, "no book is no reference")
            #expect(try await p.words.insertIfAbsent(word("w", bookUri: "z")) == false,
                    "a duplicate is not written, so its book is never checked")
        }
    }

    @Test("a session for a book with no row is stored with no book", arguments: PortAdapter.allCases)
    func sessionForMissingBook(_ adapter: PortAdapter) async throws {
        try await withPorts(adapter, .shared) { (p: Ports) async throws in
            try await p.addBook("a")
            try await p.sessions.record(session(1, bookUri: "z"))
            try await p.sessions.record(session(2, bookUri: "a"))
            try await p.sessions.record(session(3, bookUri: nil))
            #expect(await current(p.sessions.observeSessions(since: 0)).map(\.bookUri) == [nil, "a", nil])
        }
    }

    /// Not a contract scenario (the real adapters have no form without the library): the fakes made
    /// alone check no relation, so a test of one of them needs no book row.
    @Test("in memory, adapters made alone check no book")
    func aloneChecksNoBook() async throws {
        let bookmarks = FakeBookmarkRepository()
        let words = FakeSavedWordRepository()
        let sessions = FakeReadingSessionRepository()
        try await bookmarks.add("z", chapterIndex: 0, paragraphIndex: 0)
        #expect(try await words.insertIfAbsent(word("w", bookUri: "z")) == true)
        try await sessions.record(session(1, bookUri: "z"))
        #expect(bookmarks.stored.map(\.bookUri) == ["z"])
        #expect(words.stored.map(\.bookUri) == ["z"])
        #expect(sessions.recorded.map(\.bookUri) == ["z"])
    }
}

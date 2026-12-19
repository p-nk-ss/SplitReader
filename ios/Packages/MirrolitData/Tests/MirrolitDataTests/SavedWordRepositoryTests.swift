import Foundation
import GRDB
import MirrolitCore
import Testing
@testable import MirrolitData

/// A port of `SavedWordMapperTest.kt` and the iOS rules of `SavedWordRepositoryImpl`: `SavedWordDao.kt`'s
/// statements with Plan 4B's "Differs from Android" 2 (insert-if-absent in one statement), 6 (escaped
/// prefix search), 7 (ties by id DESC) and 8 (a note change writes only the note), live streams, and
/// the book's row changing under the words. A real GRDB database with the production schema.
struct SavedWordRepositoryTests {
    private let uri = String(repeating: "ab", count: 32)
    private let other = String(repeating: "cd", count: 32)

    /// A library and a saved-word repository on one database, the book `uri` saved.
    private func withRepository(
        on storage: Storage, crashReporter: any CrashReporter = .none,
        _ body: (LibraryFixture, SavedWordRepositoryImpl) async throws -> Void
    ) async throws {
        try await withTempDir { root in
            let fixture = try LibraryFixture(root: root, database: storage.open(in: root))
            try await fixture.library.saveBook(libraryBook(uri))
            let repository = SavedWordRepositoryImpl(database: fixture.database, crashReporter: crashReporter)
            try await body(fixture, repository)
        }
    }

    private func sample(
        _ word: String, lang: String = "en", translation: String = "t", bookUri: String? = nil,
        savedAt: Int64 = 1, note: String? = nil
    ) -> SavedWord {
        SavedWord(
            word: word, sourceLang: lang, targetLang: "ru", translation: translation, bookUri: bookUri,
            bookTitle: "Book", chapterIndex: 2, paragraphIndex: 7, contextSnippet: "ctx \(word)", note: note,
            savedAt: savedAt)
    }

    /// Every saved-word row, in id order.
    private func rows(_ f: LibraryFixture) throws -> [SavedWordRecord] {
        try f.database.writer.read { db in
            try SavedWordRecord.fetchAll(db, sql: "SELECT * FROM saved_words ORDER BY id")
        }
    }

    /// A stream's first value: the list now. Bounded.
    private func current(
        _ stream: AsyncStream<[SavedWord]>, sourceLocation: SourceLocation = #_sourceLocation
    ) async -> [SavedWord] {
        let collector = StreamCollector(stream)
        defer { collector.stop() }
        await collector.waitFor(count: 1, sourceLocation: sourceLocation)
        return collector.values.first ?? []
    }

    // MARK: SavedWordMapperTest

    @Test("roundTrip_preservesEveryField: toDomain copies every field")
    func toDomainCopiesEveryField() {
        let e = SavedWordRecord(
            id: 3, word: "w", partOfSpeech: "noun", sourceLang: "en", targetLang: "ru", translation: "t",
            bookUri: nil, bookTitle: "bt", chapterIndex: 1, paragraphIndex: 2, contextSnippet: "ctx",
            note: "n", savedAt: 99)
        let d = e.toDomain()
        #expect(d.id == e.id)
        #expect(d.word == e.word)
        #expect(d.partOfSpeech == e.partOfSpeech)
        #expect(d.sourceLang == e.sourceLang)
        #expect(d.targetLang == e.targetLang)
        #expect(d.translation == e.translation)
        #expect(d.bookUri == e.bookUri)
        #expect(d.bookTitle == e.bookTitle)
        #expect(d.chapterIndex == e.chapterIndex)
        #expect(d.paragraphIndex == e.paragraphIndex)
        #expect(d.contextSnippet == e.contextSnippet)
        #expect(d.note == e.note)
        #expect(d.savedAt == e.savedAt)
    }

    // MARK: order

    @Test("observeAll lists newest savedAt first, and equal savedAt newest id first", arguments: Storage.allCases)
    func observeAllOrder(storage: Storage) async throws {
        try await withRepository(on: storage) { _, repo in
            _ = try await repo.insertIfAbsent(sample("one", savedAt: 1))
            _ = try await repo.insertIfAbsent(sample("three", savedAt: 3))
            _ = try await repo.insertIfAbsent(sample("two", savedAt: 2))
            #expect(await current(repo.observeAll()).map(\.savedAt) == [3, 2, 1])

            _ = try await repo.insertIfAbsent(sample("tieA", savedAt: 10))
            _ = try await repo.insertIfAbsent(sample("tieB", savedAt: 10))
            let list = await current(repo.observeAll())
            #expect(list.map(\.word) == ["tieB", "tieA", "three", "two", "one"])
        }
    }

    // MARK: insertIfAbsent

    @Test("insertIfAbsent writes once per exact (word, sourceLang)", arguments: Storage.allCases)
    func insertIfAbsentOncePerWordAndLang(storage: Storage) async throws {
        try await withRepository(on: storage) { f, repo in
            #expect(try await repo.insertIfAbsent(sample("run", lang: "en", savedAt: 5)) == true)
            #expect(try await repo.insertIfAbsent(sample("run", lang: "en", savedAt: 6)) == false)
            let afterTwo = try rows(f)
            #expect(afterTwo.count == 1)
            // The row is the first insert's.
            #expect(afterTwo.first?.savedAt == 5)

            #expect(try await repo.insertIfAbsent(sample("run", lang: "de")) == true)
            // The check is exact: the use case normalises the word before it gets here.
            #expect(try await repo.insertIfAbsent(sample("Run", lang: "en")) == true)
            #expect(try rows(f).map { [$0.word, $0.sourceLang] } == [["run", "en"], ["run", "de"], ["Run", "en"]])
        }
    }

    @Test("insertIfAbsent stores every field as given, with a new id")
    func insertIfAbsentStoresEveryField() async throws {
        try await withRepository(on: .inMemory) { f, repo in
            let word = SavedWord(
                id: 77, word: "w", partOfSpeech: "noun", sourceLang: "en", targetLang: "ru", translation: "t",
                bookUri: uri, bookTitle: "bt", chapterIndex: 1, paragraphIndex: 2, contextSnippet: "ctx",
                note: "n", savedAt: 99)
            #expect(try await repo.insertIfAbsent(word) == true)
            let row = try #require(try rows(f).first)
            #expect(row.id == 1)
            #expect(row == SavedWordRecord(
                id: 1, word: "w", partOfSpeech: "noun", sourceLang: "en", targetLang: "ru", translation: "t",
                bookUri: uri, bookTitle: "bt", chapterIndex: 1, paragraphIndex: 2, contextSnippet: "ctx",
                note: "n", savedAt: 99))
        }
    }

    /// Review Focus 1. GRDB serialises every write, so these 20 tasks never truly interleave inside
    /// SQLite: what this proves is that the check and the insert are one statement in one write (a
    /// find-then-insert across two writes, or a plain INSERT, leaves more than one row), not that the
    /// statement survives a real interleaving.
    @Test("20 concurrent insertIfAbsent of one word: exactly one true and one row")
    func concurrentInsertsLeaveOneRow() async throws {
        try await withRepository(on: .file) { f, repo in
            let results = try await withThrowingTaskGroup(of: Bool.self) { group in
                for _ in 0..<20 {
                    group.addTask { try await repo.insertIfAbsent(self.sample("run", lang: "en")) }
                }
                var all: [Bool] = []
                for try await result in group { all.append(result) }
                return all
            }
            #expect(results.filter { $0 }.count == 1)
            #expect(try rows(f).count == 1)
        }
    }

    // MARK: observeByLang

    @Test("observeByLang lists only that language, newest first", arguments: Storage.allCases)
    func observeByLangFilters(storage: Storage) async throws {
        try await withRepository(on: storage) { _, repo in
            _ = try await repo.insertIfAbsent(sample("a", lang: "de", savedAt: 1))
            _ = try await repo.insertIfAbsent(sample("b", lang: "en", savedAt: 2))
            _ = try await repo.insertIfAbsent(sample("c", lang: "de", savedAt: 3))
            _ = try await repo.insertIfAbsent(sample("d", lang: "de", savedAt: 3))
            #expect(await current(repo.observeByLang("de")).map(\.word) == ["d", "c", "a"])
            #expect(await current(repo.observeByLang("fr")).isEmpty)
        }
    }

    // MARK: search (Review Focus 3)

    private func addSearchWords(_ repo: SavedWordRepositoryImpl) async throws {
        _ = try await repo.insertIfAbsent(sample("run", translation: "бежать", savedAt: 5))
        _ = try await repo.insertIfAbsent(sample("rush", translation: "спешить", savedAt: 4))
        _ = try await repo.insertIfAbsent(sample("100%", translation: "сто", savedAt: 3))
        _ = try await repo.insertIfAbsent(sample("a_b", translation: "x", savedAt: 2))
        _ = try await repo.insertIfAbsent(sample("ab", translation: "running", savedAt: 1))
    }

    /// `search(query)`'s first value, as words. A failed read delivers no value: a recorded issue.
    private func searched(
        _ repo: SavedWordRepositoryImpl, _ query: String, sourceLocation: SourceLocation = #_sourceLocation
    ) async -> [String] {
        await current(repo.search(query), sourceLocation: sourceLocation).map(\.word)
    }

    @Test("search is a prefix match on word or translation", arguments: Storage.allCases)
    func searchPrefixOnWordOrTranslation(storage: Storage) async throws {
        try await withRepository(on: storage) { _, repo in
            try await addSearchWords(repo)
            // run and rush by their word, ab by its translation "running".
            #expect(await searched(repo, "ru") == ["run", "rush", "ab"])
            // A prefix, not a substring: "un" is inside "run" and "running".
            #expect(await searched(repo, "un").isEmpty)
        }
    }

    @Test("search folds ASCII case only", arguments: Storage.allCases)
    func searchFoldsAsciiOnly(storage: Storage) async throws {
        try await withRepository(on: storage) { _, repo in
            try await addSearchWords(repo)
            #expect(await searched(repo, "RU") == ["run", "rush", "ab"])
            #expect(await searched(repo, "бе") == ["run"])
            #expect(await searched(repo, "БЕ").isEmpty)
        }
    }

    @Test("search treats %, _ and \\ literally", arguments: Storage.allCases)
    func searchWildcardsAreLiteral(storage: Storage) async throws {
        try await withRepository(on: storage) { _, repo in
            try await addSearchWords(repo)
            #expect(await searched(repo, "%").isEmpty)
            #expect(await searched(repo, "100%") == ["100%"])
            #expect(await searched(repo, "a_") == ["a_b"])
            // No word starts with a backslash; the read must not fail on a pattern holding one.
            #expect(await searched(repo, "\\").isEmpty)
        }
    }

    @Test("a backslash query finds only words that start with a backslash", arguments: Storage.allCases)
    func searchBackslash(storage: Storage) async throws {
        try await withRepository(on: storage) { _, repo in
            _ = try await repo.insertIfAbsent(sample("\\a", savedAt: 2))
            _ = try await repo.insertIfAbsent(sample("%a", savedAt: 1))
            #expect(await searched(repo, "\\") == ["\\a"])
        }
    }

    @Test("a quote in the query is text, not SQL", arguments: Storage.allCases)
    func searchQuote(storage: Storage) async throws {
        let crashes = FakeCrashReporter()
        try await withRepository(on: storage, crashReporter: crashes) { _, repo in
            try await addSearchWords(repo)
            _ = try await repo.insertIfAbsent(sample("x'y", savedAt: 0))
            #expect(await searched(repo, "x'") == ["x'y"])
            #expect(await searched(repo, "a'").isEmpty)
            #expect(crashes.calls.isEmpty)
        }
    }

    /// The caller trims (`kotlinTrim`) before searching; the repository uses the query as given.
    @Test("an empty query lists every word; spaces are part of the query", arguments: Storage.allCases)
    func searchEmptyAndSpaces(storage: Storage) async throws {
        try await withRepository(on: storage) { _, repo in
            try await addSearchWords(repo)
            #expect(await searched(repo, "") == ["run", "rush", "100%", "a_b", "ab"])
            #expect(await searched(repo, " ru").isEmpty)
            #expect(await searched(repo, "ru ").isEmpty)
        }
    }

    @Test("likePrefix escapes \\, % and _ with a backslash and appends %")
    func likePrefixEscapes() {
        #expect(SavedWordRepositoryImpl.likePrefix("ru") == "ru%")
        #expect(SavedWordRepositoryImpl.likePrefix("a%b_c\\d") == "a\\%b\\_c\\\\d%")
        #expect(SavedWordRepositoryImpl.likePrefix("") == "%")
    }

    // MARK: updateNote and delete

    @Test("updateNote changes only the note", arguments: Storage.allCases)
    func updateNoteChangesOnlyNote(storage: Storage) async throws {
        try await withRepository(on: storage) { f, repo in
            _ = try await repo.insertIfAbsent(sample("a", bookUri: uri, savedAt: 4, note: "old"))
            _ = try await repo.insertIfAbsent(sample("b", savedAt: 5))
            let before = try rows(f)
            let target = try #require(before.first)

            try await repo.updateNote(id: target.id, note: "new")

            var expected = before
            expected[0].note = "new"
            #expect(try rows(f) == expected)
        }
    }

    /// Review Focus 5: a note saved for a word deleted meanwhile.
    @Test("updateNote and delete for a missing id change nothing and do not throw", arguments: Storage.allCases)
    func missingIdIsNotAnError(storage: Storage) async throws {
        try await withRepository(on: storage) { f, repo in
            _ = try await repo.insertIfAbsent(sample("a", savedAt: 1))
            _ = try await repo.insertIfAbsent(sample("b", savedAt: 2))
            let gone = try #require(try rows(f).last).id
            try await repo.delete(id: gone)
            let before = try rows(f)

            await #expect(throws: Never.self) { try await repo.updateNote(id: gone, note: "n") }
            await #expect(throws: Never.self) { try await repo.delete(id: gone) }
            #expect(try rows(f) == before)
        }
    }

    @Test("delete removes that row only", arguments: Storage.allCases)
    func deleteRemovesThatRowOnly(storage: Storage) async throws {
        try await withRepository(on: storage) { f, repo in
            _ = try await repo.insertIfAbsent(sample("a", savedAt: 1))
            _ = try await repo.insertIfAbsent(sample("b", savedAt: 2))
            _ = try await repo.insertIfAbsent(sample("c", savedAt: 3))
            let middle = try #require(try rows(f).dropFirst().first).id
            try await repo.delete(id: middle)
            #expect(try rows(f).map(\.word) == ["a", "c"])
        }
    }

    // MARK: the stream

    @Test("a stream gives the current list, then a new list after an insert, a note change and a delete",
          arguments: Storage.allCases)
    func streamIsLive(storage: Storage) async throws {
        try await withRepository(on: storage) { f, repo in
            _ = try await repo.insertIfAbsent(sample("a", savedAt: 1))
            let collector = StreamCollector(repo.observeAll())
            defer { collector.stop() }

            await collector.waitFor(count: 1)
            #expect(collector.values.map { $0.map(\.word) } == [["a"]])

            _ = try await repo.insertIfAbsent(sample("b", savedAt: 2))
            await collector.waitFor(count: 2)
            #expect(collector.values.last?.map(\.word) == ["b", "a"])

            let a = try #require(try rows(f).first).id
            try await repo.updateNote(id: a, note: "n")
            await collector.waitFor(count: 3)
            #expect(collector.values.last?.map(\.note) == [nil, "n"])

            try await repo.delete(id: a)
            await collector.waitFor(count: 4)
            #expect(collector.values.last?.map(\.word) == ["b"])

            // A refused insert and a note set to the note it already has deliver nothing (the update
            // re-reads the table, and `removeDuplicates` drops the equal list); the insert after them
            // is what is awaited.
            let b = try #require(try rows(f).first).id
            try await repo.updateNote(id: b, note: "m")
            await collector.waitFor(count: 5)
            #expect(try await repo.insertIfAbsent(sample("b", savedAt: 9)) == false)
            try await repo.updateNote(id: b, note: "m")
            _ = try await repo.insertIfAbsent(sample("c", savedAt: 3))
            await collector.waitFor(count: 6)
            #expect(collector.values.last?.map(\.word) == ["c", "b"])
            #expect(collector.values.count == 6)
        }
    }

    /// Stopping the collector cancels the observation, so a replaced stream (a search the user typed
    /// past) reads nothing more: after it, a read that would fail is never made. Run on the in-memory
    /// queue, where a live observation re-reads inside the write that changed the table. Its report is
    /// then very likely queued before the second observation's, but each observation has its own
    /// queue, so the order is not guaranteed. The second observation's report is the event the test
    /// waits for, so a leaked observation can rarely go unseen; correct code never fails the test.
    @Test("a stream ends when its collector stops, and its observation with it")
    func endsWhenCollectorStops() async throws {
        let crashes = FakeCrashReporter()
        try await withRepository(on: .inMemory, crashReporter: crashes) { f, repo in
            _ = try await repo.insertIfAbsent(sample("ru", savedAt: 1))
            let first = StreamCollector(repo.search("r"))
            await first.waitFor(count: 1)
            first.stop()
            await first.waitForEnd()
            #expect(crashes.calls.isEmpty)

            // A live observation of the first stream would now fail its re-read and report.
            try await breakSavedWordsTable(f)
            let second = StreamCollector(repo.observeAll())
            defer { second.stop() }
            await second.waitForEnd()

            #expect(crashes.calls.count == 1)
        }
    }

    @Test("a failed read is reported once and ends the stream", arguments: Storage.allCases)
    func failedReadIsReported(storage: Storage) async throws {
        let crashes = FakeCrashReporter()
        try await withRepository(on: storage, crashReporter: crashes) { f, repo in
            let collector = StreamCollector(repo.observeByLang("en"))
            defer { collector.stop() }
            await collector.waitFor(count: 1)

            try await breakSavedWordsTable(f)

            await collector.waitForEnd()
            #expect(collector.values.count == 1)
            #expect(crashes.calls.count == 1)
            #expect(crashes.calls.first?.message == "Saved words read failed")
            // A `DatabaseError` because `breakSavedWordsTable` leaves a table the query cannot read.
            #expect(crashes.calls.first?.error is DatabaseError)
        }
    }

    /// The query no longer runs: `saved_words` comes back without its columns.
    private func breakSavedWordsTable(_ f: LibraryFixture) async throws {
        try await f.database.writer.write { db in
            try db.execute(sql: "DROP TABLE saved_words")
            try db.execute(sql: "CREATE TABLE saved_words (word TEXT NOT NULL)")
            try db.execute(sql: "INSERT INTO saved_words (word) VALUES ('w')")
        }
    }

    /// A real observation cannot be made to fail with `CancellationError`, so the handler every
    /// observation error goes through is called directly.
    @Test("a cancelled saved-words read is not reported, and ends the stream")
    func cancelledReadIsNotReported() async {
        let crashes = FakeCrashReporter()
        let (stream, continuation) = AsyncStream.makeStream(of: [SavedWord].self)
        let collector = StreamCollector(stream)
        defer { collector.stop() }

        SavedWordRepositoryImpl.readFailed(CancellationError(), crashReporter: crashes, continuation: continuation)

        await collector.waitForEnd()
        #expect(crashes.calls.isEmpty)
    }

    @Test("any other read error is reported once as \"Saved words read failed\", and ends the stream")
    func otherReadErrorIsReported() async {
        struct Broken: Error {}
        let crashes = FakeCrashReporter()
        let (stream, continuation) = AsyncStream.makeStream(of: [SavedWord].self)
        let collector = StreamCollector(stream)
        defer { collector.stop() }

        SavedWordRepositoryImpl.readFailed(Broken(), crashReporter: crashes, continuation: continuation)

        await collector.waitForEnd()
        #expect(crashes.calls.count == 1)
        #expect(crashes.calls.first?.message == "Saved words read failed")
        #expect(crashes.calls.first?.error is Broken)
    }

    // MARK: Review Focus 5: the book under the words changes

    @Test("words stay when their book is Removed, and after a hard delete with bookUri NULL",
          arguments: Storage.allCases)
    func wordsOutliveTheirBook(storage: Storage) async throws {
        try await withRepository(on: storage) { f, repo in
            _ = try await repo.insertIfAbsent(sample("run", bookUri: uri, savedAt: 1))

            try await f.library.removeBook(uri)
            let afterRemove = try #require(await current(repo.observeAll()).first)
            #expect(afterRemove.word == "run")
            #expect(afterRemove.bookUri == uri)

            try await f.library.deleteBook(uri)
            let afterDelete = try #require(await current(repo.observeAll()).first)
            #expect(afterDelete.word == "run")
            #expect(afterDelete.bookUri == nil)
            #expect(afterDelete.bookTitle == "Book")
            #expect(afterDelete.id == afterRemove.id)
        }
    }

    @Test("insertIfAbsent for a uri without a book row throws and writes nothing", arguments: Storage.allCases)
    func insertWithoutBookThrows(storage: Storage) async throws {
        try await withRepository(on: storage) { f, repo in
            let error = await #expect(throws: DatabaseError.self) {
                try await repo.insertIfAbsent(sample("run", bookUri: other))
            }
            #expect(error?.extendedResultCode == .SQLITE_CONSTRAINT_FOREIGNKEY, "\(String(describing: error))")
            let remaining = try rows(f)
            #expect(remaining.isEmpty)
        }
    }

    @Test("a word with no book is written", arguments: Storage.allCases)
    func insertWithoutBookUri(storage: Storage) async throws {
        try await withRepository(on: storage) { f, repo in
            #expect(try await repo.insertIfAbsent(sample("run", bookUri: nil)) == true)
            let row = try #require(try rows(f).first)
            #expect(row.bookUri == nil)
        }
    }

    // MARK: Review Focus 5: many words

    @Test("1,000 words written oldest first arrive newest first", arguments: Storage.allCases)
    func thousandWordsInOrder(storage: Storage) async throws {
        try await withRepository(on: storage) { f, repo in
            try await f.database.writer.write { db in
                for i in 1...1_000 {
                    try db.execute(
                        sql: """
                            INSERT INTO saved_words (word, sourceLang, targetLang, translation, bookTitle,
                                chapterIndex, paragraphIndex, contextSnippet, savedAt)
                            VALUES (?, 'en', 'ru', 't', 'T', 0, 0, '', ?)
                            """,
                        arguments: ["w\(i)", i])
                }
            }
            let list = await current(repo.observeAll())
            #expect(list.count == 1_000)
            #expect(list.map(\.savedAt) == (1...1_000).reversed().map(Int64.init))
        }
    }
}

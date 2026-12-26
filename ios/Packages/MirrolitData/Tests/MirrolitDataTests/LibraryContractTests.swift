import Foundation
import MirrolitCore
import MirrolitCoreTestSupport
import Testing
@testable import MirrolitData

/// Which adapter of a Core port a contract scenario runs on: the in-memory one every test target
/// links (`MirrolitCoreTestSupport`) or the real one in this package.
enum PortAdapter: String, CaseIterable, CustomTestStringConvertible, Sendable {
    case inMemory, real
    var testDescription: String { rawValue }
}

/// `BookLibraryRepository`'s rules, run against `FakeBookLibraryRepository` and
/// `BookLibraryRepositoryImpl` on an in-memory GRDB database: what the fake must keep true to the
/// real one (the Core and app tests read the fake). The real one's clock ticks one millisecond per
/// stamp (`LibraryFixture`), the fake's database clock the same, so no two stamps are equal and an
/// insertion order can never pass for `lastOpenedAt DESC`.
///
/// Rules of the real adapter this suite does not run (and the fake does not model): a cover outside
/// the files folder is stored as none (the fake keeps it as given); a failed read is reported once
/// per outage and observed again after a pause (the fake's `failRead` only withholds a new stream's
/// first list); GRDB's `CancellationError` in a cancelled task (the fake's opt-in `cancellable`). The
/// relations with bookmarks, notes, saved words and reading sessions need adapters over one shared
/// database (`InMemoryDatabase`); they are their own suite.
struct BookLibraryContractTests {
    private struct Subject {
        let library: any BookLibraryRepository
        let filesDir: URL
    }

    private func withLibrary(_ adapter: PortAdapter, _ body: (Subject) async throws -> Void) async throws {
        try await withTempDir { root in
            switch adapter {
            case .inMemory:
                let filesDir = root.appendingPathComponent("files", isDirectory: true)
                try FileManager.default.createDirectory(at: filesDir, withIntermediateDirectories: true)
                try await body(Subject(library: FakeBookLibraryRepository(), filesDir: filesDir))
            case .real:
                let fixture = try LibraryFixture(root: root)
                try await body(Subject(library: fixture.library, filesDir: fixture.filesDir))
            }
        }
    }

    private func book(_ uri: String, title: String = "T", author: String = "A", chapters: Int = 2, cover: String? = nil) -> Book {
        Book(
            title: title, author: author,
            chapters: (0..<chapters).map { Chapter(index: $0, title: "C\($0)", paragraphs: ["p"]) },
            filePath: uri, coverPath: cover)
    }

    private func uris(_ books: [LibraryBook]) -> [String] { books.map(\.uri) }

    @Test("the library is most recently opened first: a saved and a touched book move to the top", arguments: PortAdapter.allCases)
    func orderByLastOpened(_ adapter: PortAdapter) async throws {
        try await withLibrary(adapter) { s in
            try await s.library.saveBook(book("a"))
            try await s.library.saveBook(book("b"))
            #expect(try await uris(s.library.allBooks()) == ["b", "a"], "the later save first")

            try await s.library.touchBook("a")
            #expect(try await uris(s.library.allBooks()) == ["a", "b"], "a touched book moves to the top")

            try await s.library.saveBook(book("b"))
            #expect(try await uris(s.library.allBooks()) == ["b", "a"], "a re-saved book moves to the top")
        }
    }

    @Test("a list equal to the last one delivered is not delivered again", arguments: PortAdapter.allCases)
    func equalListNotDeliveredAgain(_ adapter: PortAdapter) async throws {
        try await withLibrary(adapter) { s in
            let stream = StreamCollector(s.library.getAllBooks())
            defer { stream.stop() }
            await stream.waitFor(count: 1)
            try await s.library.saveBook(book("a"))
            await stream.waitFor(count: 2)
            try await s.library.saveBook(book("b"))
            await stream.waitFor(count: 3)
            try await s.library.removeBook("b")
            await stream.waitFor(count: 4)

            // Changes the table, not the library: a removed row's time.
            try await s.library.touchBook("b")
            try await s.library.saveBook(book("c"))
            await stream.waitFor(count: 5)

            #expect(stream.values.map(uris) == [[], ["a"], ["b", "a"], ["a"], ["c", "a"]])
        }
    }

    @Test("a removed book is absent from every read but stored", arguments: PortAdapter.allCases)
    func removedBookOnlyStored(_ adapter: PortAdapter) async throws {
        try await withLibrary(adapter) { s in
            let stream = StreamCollector(s.library.getAllBooks())
            defer { stream.stop() }
            await stream.waitFor(count: 1)
            try await s.library.saveBook(book("a"))
            try await s.library.saveBook(book("b"))
            try await s.library.removeBook("a")
            await stream.waitFor(count: 4)

            #expect(uris(stream.values.last ?? []) == ["b"])
            #expect(try await uris(s.library.allBooks()) == ["b"])
            #expect(try await s.library.bookCount() == 1)
            #expect(try await s.library.exists("a") == false)
            #expect(try await s.library.exists("b") == true)
            #expect(try await s.library.stored("a") == StoredBook(uri: "a", contentKey: "a", removed: true))
            #expect(try await s.library.stored("b") == StoredBook(uri: "b", contentKey: "b", removed: false))
            #expect(try await s.library.stored("z") == nil)

            try await s.library.saveBook(book("a"))
            #expect(try await uris(s.library.allBooks()) == ["a", "b"], "a save brings a removed book back, on top")
            #expect(try await s.library.stored("a") == StoredBook(uri: "a", contentKey: "a", removed: false))

            try await s.library.removeBook("a")
            try await s.library.deleteBook("a")
            #expect(try await s.library.stored("a") == nil, "delete takes a removed row too")
        }
    }

    @Test("a re-save updates the row in place: new metadata, the stored cover kept while its file is there", arguments: PortAdapter.allCases)
    func resaveKeepsCover(_ adapter: PortAdapter) async throws {
        try await withLibrary(adapter) { s in
            let coverFile = s.filesDir.appendingPathComponent("covers/a.jpg")
            try FileManager.default.createDirectory(at: coverFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([1, 2, 3]).write(to: coverFile)

            try await s.library.saveBook(book("a", cover: coverFile.path))
            try await s.library.saveBook(book("a", title: "T2", author: "B", chapters: 3))
            let saved = try #require(try await s.library.allBooks().first)
            #expect(saved.title == "T2")
            #expect(saved.author == "B")
            #expect(saved.chapterCount == 3)
            #expect(saved.coverPath == coverFile.path, "no cover given: the stored one is kept")

            try FileManager.default.removeItem(at: coverFile)
            try await s.library.saveBook(book("a"))
            #expect(try await s.library.allBooks().first?.coverPath == nil, "a stored cover whose file is gone is not kept")
        }
    }

    @Test("a removed book's stored cover is not inherited by the save that brings it back", arguments: PortAdapter.allCases)
    func removedCoverNotInherited(_ adapter: PortAdapter) async throws {
        try await withLibrary(adapter) { s in
            let coverFile = s.filesDir.appendingPathComponent("covers/a.jpg")
            try FileManager.default.createDirectory(at: coverFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data([1, 2, 3]).write(to: coverFile)

            try await s.library.saveBook(book("a", cover: coverFile.path))
            try await s.library.removeBook("a")
            try await s.library.saveBook(book("a"))
            #expect(try await s.library.allBooks().first?.coverPath == nil)
        }
    }

    @Test("a second consumer gets the current list first", arguments: PortAdapter.allCases)
    func secondConsumerGetsCurrentList(_ adapter: PortAdapter) async throws {
        try await withLibrary(adapter) { s in
            let first = StreamCollector(s.library.getAllBooks())
            defer { first.stop() }
            await first.waitFor(count: 1)
            try await s.library.saveBook(book("a"))
            try await s.library.saveBook(book("b"))
            await first.waitFor(count: 3)

            let second = StreamCollector(s.library.getAllBooks())
            defer { second.stop() }
            await second.waitFor(count: 1)
            #expect(second.values.map(uris) == [["b", "a"]])

            try await s.library.saveBook(book("c"))
            await first.waitFor(count: 4)
            await second.waitFor(count: 2)
            #expect(first.values.last.map(uris) == ["c", "b", "a"])
            #expect(second.values.map(uris) == [["b", "a"], ["c", "b", "a"]])
        }
    }

    @Test("allBooks reads what the stream delivers", arguments: PortAdapter.allCases)
    func allBooksEqualsStream(_ adapter: PortAdapter) async throws {
        try await withLibrary(adapter) { s in
            let stream = StreamCollector(s.library.getAllBooks())
            defer { stream.stop() }
            await stream.waitFor(count: 1)
            try await s.library.saveBook(book("a"))
            try await s.library.saveBook(book("b"))
            try await s.library.saveBook(book("c"))
            try await s.library.touchBook("b")
            try await s.library.removeBook("c")
            await stream.waitFor(count: 6)

            // Most recently opened first is [b, a]; insertion order would be [a, b].
            let read = try await s.library.allBooks()
            #expect(uris(read) == ["b", "a"])
            #expect(stream.values.last == read)
        }
    }
}

/// `ReadingPreferences`' rules, run against `FakeReadingPreferences` and `ReadingProgressManager`
/// over `InMemoryKeyValueStore`. "Stored" is the manager's store seeded before it is made, and the
/// fake's `init` arguments. The port has no `copyBook`.
///
/// Rules of the real manager this suite does not run (the fake does not model them): an unknown
/// stored language code (the target reads English, a book's source reads nil); a stored value of
/// the wrong type; values read back by a new instance over the same store (the fake has no store);
/// "an equal appearance is not written again" is checked as "not published" (no recording store).
struct ReadingPreferencesContractTests {
    /// What is stored before the adapter is made.
    private struct Stored {
        var translatorName: String?
        var textSize: Float?
    }

    private func preferences(_ adapter: PortAdapter, _ stored: Stored = Stored()) -> any ReadingPreferences {
        switch adapter {
        case .inMemory:
            var appearance = ReadingAppearance.defaults
            if let textSize = stored.textSize { appearance.textSize = textSize }
            return FakeReadingPreferences(translatorName: stored.translatorName, appearance: appearance)
        case .real:
            let store = InMemoryKeyValueStore()
            if let name = stored.translatorName { store.set(name, forKey: "translator_provider") }
            if let textSize = stored.textSize { store.set(textSize, forKey: "text_size") }
            return ReadingProgressManager(store: store)
        }
    }

    @Test("a stored translator name this app does not have reads as no choice", arguments: PortAdapter.allCases)
    func unknownTranslatorNameIsNoChoice(_ adapter: PortAdapter) {
        #expect(preferences(adapter, Stored(translatorName: "LIBRE_TRANSLATE")).getTranslatorProvider() == nil)
        #expect(preferences(adapter, Stored(translatorName: "QUICK_TRANSLATE")).getTranslatorProvider() == .quickTranslate)
        #expect(preferences(adapter).getTranslatorProvider() == nil)
    }

    @Test("a chosen translator is read back until cleared", arguments: PortAdapter.allCases)
    func translatorRoundTrip(_ adapter: PortAdapter) {
        let prefs = preferences(adapter)
        prefs.setTranslatorProvider(.deepl)
        #expect(prefs.getTranslatorProvider() == .deepl)
        prefs.clearTranslatorProvider()
        #expect(prefs.getTranslatorProvider() == nil)
    }

    @Test("an update equal to the current appearance, after sanitizing, is not published", arguments: PortAdapter.allCases)
    func equalAppearanceNotPublished(_ adapter: PortAdapter) async {
        let prefs = preferences(adapter)
        let updates = StreamCollector(prefs.appearanceUpdates())
        defer { updates.stop() }

        prefs.updateAppearance { $0 }
        prefs.updateAppearance { var a = $0; a.textSize = 1_000; return a }
        prefs.updateAppearance { var a = $0; a.textSize = 5_000; return a }   // sanitizes to the same
        prefs.updateAppearance { _ in .defaults }
        await updates.waitFor(count: 3)

        let max = ReadingDefaults.TEXT_SIZE_RANGE.upperBound
        #expect(updates.values.map(\.textSize) == [ReadingDefaults.TEXT_SIZE, max, ReadingDefaults.TEXT_SIZE])
    }

    @Test("the appearance is sanitized on write and on read", arguments: PortAdapter.allCases)
    func appearanceSanitized(_ adapter: PortAdapter) {
        let max = ReadingDefaults.TEXT_SIZE_RANGE.upperBound
        let prefs = preferences(adapter)
        prefs.updateAppearance { var a = $0; a.textSize = 1_000; return a }
        #expect(prefs.appearance.textSize == max, "on write")

        #expect(preferences(adapter, Stored(textSize: 1_000)).appearance.textSize == max, "on read")
    }

    @Test("forgetBook forgets every per-book value of that book only", arguments: PortAdapter.allCases)
    func forgetBookForgetsOneBook(_ adapter: PortAdapter) {
        let prefs = preferences(adapter)
        for uri in ["a", "b"] {
            prefs.saveReadingPosition(uri, ReadingPosition(chapter: 2, paragraph: 3, offset: 4))
            prefs.saveProgress(uri, 0.5)
            prefs.saveExcerpt(uri, "x")
            prefs.markFinished(uri)
            prefs.setSourceLanguage(uri, .german)
        }

        prefs.forgetBook("a")

        #expect(prefs.getReadingPosition("a") == .START)
        #expect(prefs.getProgress("a") == nil)
        #expect(prefs.getExcerpt("a") == nil)
        #expect(prefs.isFinished("a") == false)
        #expect(prefs.getSourceLanguage("a") == nil)
        #expect(prefs.getReadingPosition("b") == ReadingPosition(chapter: 2, paragraph: 3, offset: 4))
        #expect(prefs.getProgress("b") == 0.5)
        #expect(prefs.getExcerpt("b") == "x")
        #expect(prefs.isFinished("b"))
        #expect(prefs.getSourceLanguage("b") == .german)
    }
}

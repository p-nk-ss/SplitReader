import CryptoKit
import Foundation
import GRDB
import MirrolitCore
import Testing
@testable import MirrolitData

/// The Library with its real pieces (Tasks 2–5) wired as the app's container wires them, over a
/// per-test folder, importing real fixture books from `e2e/books`. Includes the cases of
/// `RemovedBookTest.kt` that need the use cases, the reading data, the book files or the
/// entitlement (the repository-only ones are in `RemovedBookTests`).
struct LibraryIntegrationTests {
    // ── Imports ─────────────────────────────────────────────────────────────

    /// Plain: the per-test folder. Symlinked: the same layout reached through a symlink, as a
    /// device reaches its container as `/var/…` while its real path is `/private/var/…`. Mixed:
    /// through the symlink, but the parsers are given the resolved spelling -- one spelling of the
    /// folder in the cover path a parser returns, another in the repository's `filesDir`.
    enum Root: String, CaseIterable, CustomTestStringConvertible, Sendable {
        case plain, symlinked, mixedSpellings
        var testDescription: String { rawValue }

        /// The stack's root, and the parsers' root when it is spelled otherwise.
        func make(in dir: URL) throws -> (root: URL, parserRoot: URL?) {
            if self == .plain { return (dir.appendingPathComponent("app", isDirectory: true), nil) }
            let real = dir.appendingPathComponent("real", isDirectory: true)
            try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
            let link = dir.appendingPathComponent("link", isDirectory: true)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
            return (link, self == .mixedSpellings ? real.resolvingSymlinksInPath() : nil)
        }
    }

    @Test("three formats import and show their covers' files on disk", arguments: Root.allCases)
    func threeFormats(root: Root) async throws {
        try await withStack(root: root) { s in
            let epub = try await s.importFixture("cover-b.epub")
            let fb2 = try await s.importFixture("full-features.fb2")
            let mobi = try await s.importFixture("plain.mobi")

            let keys = try [s.key("cover-b.epub"), s.key("full-features.fb2"), s.key("plain.mobi")]
            #expect([epub, fb2, mobi] == keys.map { .opened(uri: $0) })
            let books = await s.books()
            #expect(Set(books.map(\.uri)) == Set(keys))
            #expect(Set(books.map(\.title)) == ["The Blue Cover Book", "The Complete Letters", "Plain MOBI Test"])
            // EPUB and FB2 fixtures carry a cover; the MOBI one has none.
            for key in keys.prefix(2) {
                let cover = try #require(books.first { $0.uri == key }?.coverPath)
                #expect(FileManager.default.fileExists(atPath: cover), "\(cover)")
            }
            #expect(books.first { $0.uri == keys[2] }?.coverPath == nil)
            // Stored relative to filesDir, whatever spelling of the folder the parser wrote.
            #expect(try s.column("SELECT coverPath FROM books WHERE coverPath IS NOT NULL").allSatisfy {
                $0?.hasPrefix("covers/") == true
            })
            #expect(s.names("books") == ["\(keys[0]).epub", "\(keys[1]).fb2", "\(keys[2]).mobi"].sorted())
        }
    }

    @Test("the fourth book is refused and leaves no file")
    func fourthRefused() async throws {
        try await withStack { s in
            for name in ["cover-b.epub", "full-features.fb2", "plain.mobi"] {
                _ = try await s.importFixture(name)
            }
            let books = s.names("books"), covers = s.names("covers"), images = s.names("images")

            #expect(try await s.importFixture("en-novel.epub") == .limitReached)

            #expect(try await s.library.bookCount() == 3)
            #expect(s.names("books") == books)
            #expect(s.names("covers") == covers)
            #expect(s.names("images") == images)
        }
    }

    @Test("corrupt.epub, drm.mobi and kf8.azw3 fail cleanly and use no slot")
    func failuresUseNoSlot() async throws {
        try await withStack { s in
            for name in ["corrupt.epub", "drm.mobi", "kf8.azw3"] {
                let outcome = try await s.importFixture(name)
                guard case .failed(let message) = outcome else {
                    Issue.record("\(name): \(outcome)")
                    continue
                }
                #expect(!message.isEmpty)
            }
            #expect(try await s.library.bookCount() == 0)
            #expect(try s.column("SELECT uri FROM books") == [])
            #expect(s.names("books") == [])
            #expect(s.names("covers") == [])
            #expect(s.names("images") == [])
            // Three slots are still free.
            for name in ["cover-b.epub", "full-features.fb2", "plain.mobi"] {
                #expect(try await s.importFixture(name) == .opened(uri: s.key(name)))
            }
        }
    }

    @Test("the same file imported twice is one card")
    func sameFileTwice() async throws {
        try await withStack { s in
            let key = try s.key("cover-b.epub")
            async let first = s.importFixture("cover-b.epub")
            async let second = s.importFixture("cover-b.epub")
            #expect(try await [first, second] == [.opened(uri: key), .opened(uri: key)])
            #expect(try await s.importFixture("cover-b.epub") == .opened(uri: key))

            #expect(await s.books().map(\.uri) == [key])
            #expect(s.names("books") == ["\(key).epub"])
        }
    }

    @Test("a removed book imported again returns with its place and bookmarks")
    func removedReturnsWithItsPlace() async throws {
        try await withStack { s in
            let key = try await s.importAndMark("cover-b.epub")
            try await s.delete.delete(key, alsoReadingData: false)
            #expect(s.names("books") == [])

            #expect(try await s.importFixture("cover-b.epub") == .opened(uri: key))

            let books = await s.books()
            #expect(books.map(\.uri) == [key])
            #expect(books.first?.coverPath.map { FileManager.default.fileExists(atPath: $0) } == true)
            #expect(try s.column("SELECT chapterIndex || '/' || paragraphIndex FROM bookmarks") == ["1/0"])
            #expect(try s.column("SELECT body FROM notes") == ["mine"])
            #expect(s.preferences.getReadingPosition(key) == ReadingPosition(chapter: 1, paragraph: 0, offset: 12))
            #expect(s.preferences.getProgress(key) == 0.6)
        }
    }

    @Test("a removed book imported again, the box ticked: with nothing")
    func deletedReturnsWithNothing() async throws {
        try await withStack { s in
            let key = try await s.importAndMark("cover-b.epub")
            try await s.delete.delete(key, alsoReadingData: true)

            #expect(try await s.importFixture("cover-b.epub") == .opened(uri: key))

            #expect(await s.books().map(\.uri) == [key])
            #expect(try s.column("SELECT bookUri FROM bookmarks") == [])
            #expect(try s.column("SELECT bookUri FROM notes") == [])
            #expect(s.preferences.getReadingPosition(key) == .START)
            #expect(s.preferences.getProgress(key) == nil)
        }
    }

    @Test("an import interrupted after the copy leaves a file the sweep removes after an hour")
    func interruptedImportIsSwept() async throws {
        try await withStack { s in
            let kept = try await s.importFixture("plain.mobi")
            // The app killed mid-import: the import's file steps ran, nothing after them did (no
            // parse, no row, no cleanup). One import died after the copy, one after the adoption.
            _ = try await s.files.copyIncoming(s.fixture("tiny.epub"))
            let adoptedTemp = try await s.files.copyIncoming(s.fixture("en-novel.epub"))
            let adoptedKey = try s.key("en-novel.epub")
            _ = try await s.files.adopt(adoptedTemp, key: adoptedKey, ext: "epub")
            let before = s.names("books")
            #expect(before.count == 3)

            // A start within the hour: the files may belong to an import still running.
            s.clock.advance(by: 59 * 60)
            await s.sweep()
            #expect(s.names("books") == before)

            s.clock.advance(by: 2 * 60)
            await s.sweep()
            #expect(s.names("books") == ["\(try s.key("plain.mobi")).mobi"])
            #expect(kept == .opened(uri: try s.key("plain.mobi")))
            #expect(await s.books().count == 1)
        }
    }

    @Test("the library survives a re-created container at another path")
    func survivesMovedContainer() async throws {
        try await withTempDir { dir in
            let store = InMemoryKeyValueStore()
            let first = dir.appendingPathComponent("first", isDirectory: true)
            let key: String
            do {
                let s = try LibraryStack(root: first, store: store)
                key = try await s.importAndMark("cover-b.epub")
                _ = try await s.importFixture("full-features.fb2")
            }
            // Reinstall or restore: the same container content at another path.
            let second = dir.appendingPathComponent("second", isDirectory: true)
            try FileManager.default.moveItem(at: first, to: second)

            let s = try LibraryStack(root: second, store: store)
            let books = await s.books()
            #expect(books.count == 2)
            for book in books {
                let cover = try #require(book.coverPath)
                #expect(cover.hasPrefix(s.paths.filesDir.path), "\(cover)")
                #expect(FileManager.default.fileExists(atPath: cover), "\(cover)")
                #expect(await s.files.bookFile(for: book.uri) != nil)
            }
            #expect(try s.column("SELECT bookUri FROM bookmarks") == [key])
            #expect(s.preferences.getReadingPosition(key) == ReadingPosition(chapter: 1, paragraph: 0, offset: 12))
            // And it still opens.
            #expect(try await s.importFixture("cover-b.epub") == .opened(uri: key))
        }
    }

    @Test("imports, adds and deletes share one library lock, as in the app's container")
    func oneLibraryLock() async throws {
        try await withStack { s in
            #expect(s.importBook.lock === s.addBook.lock)
            #expect(s.delete.lock === s.addBook.lock)
        }
    }

    /// Review Focus 4 with the real pieces: the real `exists()` and the real `deleteFor()` must
    /// agree about the key. The same bytes under an EPUB name: the EPUB parser (chosen by the name,
    /// over the FB2 parser's lower priority) fails on an FB2. (An EPUB under an FB2 name still
    /// opens: the EPUB parser claims it by its magic bytes.)
    @Test("a failed import of a library book keeps its row, file, cover, bookmark and place")
    func failedImportKeepsLibraryBook() async throws {
        try await withStack { s in
            let key = try await s.importAndMark("full-features.fb2")
            let covers = s.names("covers")
            #expect(covers.count == 1)

            let outcome = try await s.importBook(s.fixture("full-features.fb2"), displayName: "full-features.epub")

            guard case .failed = outcome else {
                Issue.record("\(outcome)")
                return
            }
            #expect(try s.column("SELECT uri FROM books") == [key])
            #expect(await s.books().map(\.uri) == [key])
            #expect(s.names("books") == ["\(key).fb2"], "a library book's copy is never replaced")
            #expect(s.names("covers") == covers)
            #expect(try s.column("SELECT chapterIndex || '/' || paragraphIndex FROM bookmarks WHERE bookUri = '\(key)'") == ["1/0"])
            #expect(s.preferences.getReadingPosition(key) == ReadingPosition(chapter: 1, paragraph: 0, offset: 12))
            #expect(s.preferences.getProgress(key) == 0.6)
        }
    }

    /// An import killed after it adopted the file under a wrong extension leaves `<key>.fb2` of an
    /// EPUB; the same bytes imported again under their right name, within the hour, must not open
    /// that copy by its stored name.
    @Test("an orphan copy kept under another extension is replaced by the right one")
    func orphanCopyUnderAnotherExtension() async throws {
        try await withStack { s in
            let key = try s.key("cover-b.epub")
            let temp = try await s.files.copyIncoming(s.fixture("cover-b.epub"))
            _ = try await s.files.adopt(temp, key: key, ext: "fb2")
            #expect(s.names("books") == ["\(key).fb2"])

            #expect(try await s.importFixture("cover-b.epub") == .opened(uri: key))

            #expect(s.names("books") == ["\(key).epub"])
            #expect(await s.files.bookFile(for: key)?.lastPathComponent == "\(key).epub")
        }
    }

    // ── Refused before the copy, and cancelled ──────────────────────────────

    @Test("a 5 MB file of random bytes named video.mp4 is refused and leaves nothing in books/")
    func videoIsRefused() async throws {
        try await withStack { s in
            // Seeded: the same bytes every run (none of the parsers' magic in the first 256).
            var random = SplitMix64(seed: 0x5EED_B00C)
            var bytes = Data(capacity: 5 * 1024 * 1024)
            for _ in 0..<(5 * 1024 * 1024 / 8) {
                withUnsafeBytes(of: random.next() as UInt64) { bytes.append(contentsOf: $0) }
            }
            let video = s.paths.filesDir.deletingLastPathComponent().appendingPathComponent("video.mp4")
            try bytes.write(to: video)

            let outcome = try await s.importBook(video, displayName: "video.mp4")

            #expect(outcome == .failed(message: "Unsupported format: video.mp4\nSupported: .epub, .fb2, .fb2.xml, .mobi, .prc, .azw"))
            let books = s.paths.filesDir.appendingPathComponent("books", isDirectory: true)
            #expect(!FileManager.default.fileExists(atPath: books.path), "nothing was copied: the copy makes the folder")
            #expect(s.names("books") == [])
            #expect(try s.column("SELECT uri FROM books") == [])
        }
    }

    /// A folder (a package) named like a book has no header to read: it is not called an
    /// unsupported format; the copy refuses it with its own error and keeps nothing.
    @Test("an unreadable file named book.epub fails with its own error, not Unsupported format")
    func unreadableEpubIsNotUnsupported() async throws {
        try await withStack { s in
            let folder = s.paths.filesDir.deletingLastPathComponent().appendingPathComponent("book.epub", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

            let outcome = try await s.importBook(folder, displayName: "book.epub")

            #expect(outcome == .failed(message: "Failed to open book"))
            #expect(s.names("books") == [])
            #expect(try s.column("SELECT uri FROM books") == [])
        }
    }

    /// kf8.azw3 is taken by its header (BOOKMOBI), drm.mobi by its name: both pass the check before
    /// the copy and fail in the parser, with the parser's messages.
    @Test("kf8.azw3 and drm.mobi still fail with their own messages")
    func headerCheckPassesParserFailures() async throws {
        try await withStack { s in
            for name in ["kf8.azw3", "drm.mobi"] {
                let source = BookSource(file: s.fixture(name), fileName: name, key: try s.key(name))
                guard case .error(let parsed) = try await s.parse(source) else {
                    Issue.record("\(name) parsed")
                    continue
                }
                #expect(!parsed.hasPrefix("Unsupported format"), "\(name): \(parsed)")
                #expect(try await s.importFixture(name) == .failed(message: parsed), "\(name)")
            }
            #expect(s.names("books") == [])
        }
    }

    /// Cancelled as soon as its temp shows in `books/`: during the copy or the hash of a 96 MB
    /// file (both stop within one buffer), long before a parse could end it.
    @Test("an import cancelled during its copy or hash leaves no file and no row")
    func cancelledDuringCopy() async throws {
        try await withStack { s in
            let big = s.paths.filesDir.deletingLastPathComponent().appendingPathComponent("big.epub")
            try Data(count: 96 * 1024 * 1024).write(to: big)
            let importBook = s.importBook

            let task = Task { try await importBook(big, displayName: "big.epub") }
            let deadline = ContinuousClock.now.advanced(by: .seconds(10))
            while !s.names("books").contains(where: { $0.hasPrefix("incoming-") }), ContinuousClock.now < deadline {
                await Task.yield()
            }
            task.cancel()

            await #expect(throws: CancellationError.self) { try await task.value }
            #expect(s.names("books") == [])
            #expect(try s.column("SELECT uri FROM books") == [])
        }
    }

    @Test("an import cancelled after its parse wrote the cover leaves no file, cover or row")
    func cancelledAfterParse() async throws {
        // The EPUB parser (the registry's first) for the EPUB below.
        let parser = HeldAfterParse(ParseBookUseCase.standardParsers(crashReporter: .none)[0])
        try await withStack(parsers: [parser]) { s in
            let importBook = s.importBook, fixture = s.fixture("cover-b.epub")

            let task = Task { try await importBook(fixture, displayName: "cover-b.epub") }
            let deadline = ContinuousClock.now.advanced(by: .seconds(10))
            while !parser.parsed, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(2)) }
            #expect(s.names("covers").count == 1, "the parse has written the cover")
            task.cancel()

            await #expect(throws: CancellationError.self) { try await task.value }
            #expect(s.names("books") == [])
            #expect(s.names("covers") == [])
            #expect(try s.column("SELECT uri FROM books") == [])
        }
    }

    // ── RemovedBookTest.kt (the cases that need the use cases) ──────────────
    // Kotlin's setUp: the book added with a cover, a bookmark, a note, a place and progress. A
    // re-add is `AddBookToLibraryUseCase.add` with the parsed book, as Kotlin's `add.add(book())`.

    @Test("its bookmarks, notes, place and progress come back when the same book is added again")
    func readingDataComesBack() async throws {
        try await withStack { s in
            let key = try await s.importAndMark("cover-b.epub")
            let book = try await s.parsed("cover-b.epub")
            try await s.delete.delete(key, alsoReadingData: false)

            #expect(try await s.addBook.add(book) == .added)

            #expect(await s.books().map(\.uri) == [key])
            #expect(try s.column("SELECT chapterIndex || '/' || paragraphIndex FROM bookmarks WHERE bookUri = '\(key)'") == ["1/0"])
            #expect(try s.column("SELECT body FROM notes WHERE bookUri = '\(key)'") == ["mine"])
            #expect(s.preferences.getReadingPosition(key) == ReadingPosition(chapter: 1, paragraph: 0, offset: 12))
            #expect(s.preferences.getProgress(key) == 0.6)
        }
    }

    @Test("its files are removed whether or not the reading data is kept", arguments: [false, true])
    func filesRemovedEitherWay(alsoReadingData: Bool) async throws {
        try await withStack { s in
            let key = try await s.importAndMark("cover-b.epub")
            #expect(s.names("books") == ["\(key).epub"])
            #expect(s.names("covers").count == 1)

            try await s.delete.delete(key, alsoReadingData: alsoReadingData)

            #expect(await s.files.bookFile(for: key) == nil)
            #expect(s.names("books") == [])
            #expect(s.names("covers") == [])
            #expect(s.names("images") == [])
        }
    }

    @Test("deleting a book frees its free-tier slot")
    func deletingFreesASlot() async throws {
        try await withStack { s in
            let key = try await s.importAndMark("cover-b.epub")
            _ = try await s.importFixture("full-features.fb2")
            _ = try await s.importFixture("plain.mobi")
            #expect(try await s.library.bookCount() == AddBookToLibraryUseCase.FREE_BOOK_LIMIT)
            #expect(try await s.importFixture("en-novel.epub") == .limitReached)

            try await s.delete.delete(key, alsoReadingData: false)

            #expect(try await s.addBook.canAddNew(s.key("en-novel.epub")))
            #expect(try await s.importFixture("en-novel.epub") == .opened(uri: s.key("en-novel.epub")))
            #expect(try await s.library.bookCount() == AddBookToLibraryUseCase.FREE_BOOK_LIMIT)
        }
    }

    @Test("adding a deleted book again needs a free slot -- it is not an owned book")
    func deletedBookNeedsASlot() async throws {
        try await withStack { s in
            let key = try await s.importAndMark("cover-b.epub")
            let book = try await s.parsed("cover-b.epub")
            _ = try await s.importFixture("full-features.fb2")
            _ = try await s.importFixture("plain.mobi")
            try await s.delete.delete(key, alsoReadingData: false)
            _ = try await s.importFixture("en-novel.epub")

            #expect(try await s.addBook.canAddNew(key) == false)
            #expect(try await s.addBook.add(book) == .limitReached)
            #expect(try await s.importFixture("cover-b.epub") == .limitReached)
            #expect(try await s.library.exists(key) == false)
            #expect(try await s.library.bookCount() == AddBookToLibraryUseCase.FREE_BOOK_LIMIT)
            // The refused import left no file behind.
            #expect(await s.files.bookFile(for: key) == nil)
        }
    }

    @Test("premium adds a deleted book again past the limit, with its bookmarks")
    func premiumAddsPastTheLimit() async throws {
        try await withStack { s in
            let key = try await s.importAndMark("cover-b.epub")
            let book = try await s.parsed("cover-b.epub")
            _ = try await s.importFixture("full-features.fb2")
            _ = try await s.importFixture("plain.mobi")
            try await s.delete.delete(key, alsoReadingData: false)
            _ = try await s.importFixture("en-novel.epub")
            s.entitlement.setPremium(true)

            #expect(try await s.addBook.add(book) == .added)

            #expect(try await s.library.bookCount() == 4)
            #expect(try s.column("SELECT bookUri FROM bookmarks WHERE bookUri = '\(key)'").count == 1)
        }
    }

    @Test("deleting with the reading data deletes the row, bookmarks, notes, place and progress")
    func deletingWithTheReadingData() async throws {
        try await withStack { s in
            let key = try await s.importAndMark("cover-b.epub")
            let book = try await s.parsed("cover-b.epub")

            try await s.delete.delete(key, alsoReadingData: true)

            #expect(try s.column("SELECT uri FROM books") == [])
            #expect(try s.column("SELECT bookUri FROM bookmarks") == [])
            #expect(try s.column("SELECT bookUri FROM notes") == [])
            #expect(s.preferences.getReadingPosition(key) == .START)
            #expect(s.preferences.getProgress(key) == nil)
            #expect(s.names("books") == [])
            #expect(s.names("covers") == [])

            #expect(try await s.addBook.add(book) == .added)
            #expect(try s.column("SELECT bookUri FROM bookmarks") == [])
        }
    }

    // ── Support ─────────────────────────────────────────────────────────────

    private func withStack(
        root: Root = .plain, parsers: [any BookParser] = ParseBookUseCase.standardParsers(crashReporter: .none),
        _ body: (LibraryStack) async throws -> Void
    ) async throws {
        try await withTempDir { dir in
            let (stackRoot, parserRoot) = try root.make(in: dir)
            try await body(LibraryStack(root: stackRoot, store: InMemoryKeyValueStore(), parserRoot: parserRoot, parsers: parsers))
        }
    }
}

/// A clock the test moves by hand, starting now.
final class MovableClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date = Date()

    func now() -> Date { lock.withLock { date } }
    func advance(by seconds: TimeInterval) { lock.withLock { date += seconds } }
}

/// The Library's real pieces over `root` (`root/files`, `root/cache`): the same wiring as the
/// app's `AppContainer`, with the book files' and parsers' clock in the test's hand.
struct LibraryStack {
    let paths: AppPaths
    let clock: MovableClock
    let database: AppDatabase
    let library: BookLibraryRepositoryImpl
    let files: AppPrivateBookFiles
    let keys = FileBookContentKeys()
    let preferences: ReadingProgressManager
    let entitlement: EntitlementRepositoryImpl
    let parse: ParseBookUseCase
    let addBook: AddBookToLibraryUseCase
    let delete: DeleteBookUseCase
    let importBook: ImportBookUseCase
    let sweep: SweepOrphanBookFilesUseCase

    /// `parserRoot`: the same folder as `root` spelled otherwise, for the parsers' environment.
    /// `parsers`: the app's by default.
    init(
        root: URL, store: any KeyValueStore, clock: MovableClock = MovableClock(), parserRoot: URL? = nil,
        parsers: [any BookParser] = ParseBookUseCase.standardParsers(crashReporter: .none)
    ) throws {
        paths = AppPaths(
            filesDir: root.appendingPathComponent("files", isDirectory: true),
            cacheDir: root.appendingPathComponent("cache", isDirectory: true))
        try FileManager.default.createDirectory(at: paths.filesDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: paths.cacheDir, withIntermediateDirectories: true)
        self.clock = clock
        database = try AppDatabase(path: paths.databaseFile)
        let pauses = PauseRecorder() // never the real sleep after a failed read in a test
        library = BookLibraryRepositoryImpl(
            database: database, filesDir: paths.filesDir, crashReporter: .none, pause: { try await pauses.pause($0) })
        files = AppPrivateBookFiles(filesDir: paths.filesDir, now: { clock.now() })
        preferences = ReadingProgressManager(store: store)
        entitlement = EntitlementRepositoryImpl(store: store)
        let parserPaths = parserRoot.map {
            AppPaths(
                filesDir: $0.appendingPathComponent("files", isDirectory: true),
                cacheDir: $0.appendingPathComponent("cache", isDirectory: true))
        } ?? paths
        let environment = ParserEnvironment(filesDir: parserPaths.filesDir, cacheDir: parserPaths.cacheDir, now: { clock.now() })
        parse = ParseBookUseCase(parsers: parsers, environment: environment, crashReporter: .none)
        let lock = LibraryLock()
        addBook = AddBookToLibraryUseCase(library: library, entitlement: entitlement, lock: lock)
        delete = DeleteBookUseCase(library: library, preferences: preferences, files: files, lock: lock)
        importBook = ImportBookUseCase(
            files: files, keys: keys, library: library, addBook: addBook, parse: parse,
            maxUnwrappedBytes: environment.textBudget)
        sweep = SweepOrphanBookFilesUseCase(library: library, files: files)
    }

    func fixture(_ name: String) -> URL {
        repoRoot.appendingPathComponent("e2e/books").appendingPathComponent(name)
    }

    /// The content key of a fixture: what an import of it is keyed by.
    func key(_ name: String) throws -> String {
        let data = try Data(contentsOf: fixture(name))
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func importFixture(_ name: String) async throws -> ImportBookUseCase.Outcome {
        try await importBook(fixture(name), displayName: name)
    }

    /// Kotlin's `setUp`: imports `name`, then gives it a bookmark (1, 0), a note "mine", a place
    /// (1, 0, 12) and 60% progress. Returns its key.
    func importAndMark(_ name: String) async throws -> String {
        let key = try key(name)
        #expect(try await importFixture(name) == .opened(uri: key))
        try await database.writer.write { db in
            try db.execute(sql: """
                INSERT INTO bookmarks (bookUri, chapterIndex, paragraphIndex, createdAt) VALUES (?, 1, 0, 1)
                """, arguments: [key])
            try db.execute(sql: """
                INSERT INTO notes (bookUri, chapterIndex, paragraphIndex, body, isHighlight, createdAt, updatedAt)
                VALUES (?, 1, 0, 'mine', 0, 1, 1)
                """, arguments: [key])
        }
        preferences.saveReadingPosition(key, ReadingPosition(chapter: 1, paragraph: 0, offset: 12))
        preferences.saveProgress(key, 0.6)
        return key
    }

    /// The fixture parsed as an import parses it (Kotlin's `book()`), without adding it.
    func parsed(_ name: String) async throws -> Book {
        guard case .success(let book) = try await parse(BookSource(file: fixture(name), fileName: name, key: key(name))) else {
            throw ParseFailed(name: name)
        }
        return book
    }

    /// `getAllBooks`' first value, bounded.
    func books(sourceLocation: SourceLocation = #_sourceLocation) async -> [LibraryBook] {
        let collector = StreamCollector(library.getAllBooks())
        defer { collector.stop() }
        await collector.waitFor(count: 1, sourceLocation: sourceLocation)
        return collector.values.first ?? []
    }

    /// The names in `filesDir/dir`, sorted (none when it is not there).
    func names(_ dir: String) -> [String] {
        let url = paths.filesDir.appendingPathComponent(dir, isDirectory: true)
        return ((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []).sorted()
    }

    /// The first column of every row `sql` returns, as text.
    func column(_ sql: String) throws -> [String?] {
        try database.writer.read { db in try String?.fetchAll(db, sql: sql) }
    }

    struct ParseFailed: Error { let name: String }
}

/// SplitMix64: a small seeded generator, so "random" test bytes are the same on every run.
struct SplitMix64: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// `inner`, holding each parsed book until the importing task is cancelled (at most 10 s):
/// `parsed` says a parse has ended and its files are written.
final class HeldAfterParse: BookParser, @unchecked Sendable {
    private let inner: any BookParser
    private let lock = NSLock()
    private var _parsed = false

    init(_ inner: any BookParser) { self.inner = inner }

    var parsed: Bool { lock.withLock { _parsed } }
    var supportedExtensions: [String] { inner.supportedExtensions }
    var priority: Int { inner.priority }

    func canParse(fileName: String, mimeType: String, header: Data) -> Bool {
        inner.canParse(fileName: fileName, mimeType: mimeType, header: header)
    }

    func parse(_ source: BookSource, in env: ParserEnvironment) async throws -> Book {
        let book = try await inner.parse(source, in: env)
        lock.withLock { _parsed = true }
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !Task.isCancelled, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(2)) }
        return book
    }
}

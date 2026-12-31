import Foundation
import Testing
@testable import MirrolitCore
import MirrolitCoreTestSupport

/// A parser that claims every file and parses it into a book titled after the source's name, or
/// throws `failure`. Parses can be held at `gate`. With `log`, each parse appends "parse".
private final class ImportFakeParser: BookParser, @unchecked Sendable {
    let supportedExtensions = ["epub"]
    private let lock = NSLock()
    private let log: CallLog?
    private var _failure: FakeFailure?
    private var _sources: [BookSource] = []
    private var _gate: Gate?

    init(log: CallLog? = nil) { self.log = log }

    var failure: FakeFailure? {
        get { lock.withLock { _failure } }
        set { lock.withLock { _failure = newValue } }
    }

    /// Holds every parse until it opens; a parse checks for cancellation once let through.
    var gate: Gate? {
        get { lock.withLock { _gate } }
        set { lock.withLock { _gate = newValue } }
    }

    var sources: [BookSource] { lock.withLock { _sources } }

    func canParse(fileName: String, mimeType: String, header: Data) -> Bool { true }

    func parse(_ source: BookSource, in env: ParserEnvironment) async throws -> Book {
        lock.withLock { _sources.append(source) }
        log?.add("parse")
        if let gate {
            await gate.wait()
            try Task.checkCancellation()
        }
        if let failure { throw failure }
        return Book(title: source.fileName, author: "A", chapters: [], filePath: source.key)
    }
}

/// The use case over fakes, in a per-test directory: `incoming/` holds the files the reader picks.
private struct Harness {
    let dir: URL
    let log = CallLog()
    let library: FakeBookLibraryRepository
    let files: FakeBookFiles
    let keys = FakeBookContentKeys()
    let parser: ImportFakeParser
    let preferences = FakeReadingPreferences()
    let useCase: ImportBookUseCase
    /// A delete over the same fakes, wired as the app wires it: with the import's lock.
    let delete: DeleteBookUseCase

    init(_ dir: URL, parsers: [any BookParser]? = nil, premium: Bool = false) throws {
        self.dir = dir
        library = FakeBookLibraryRepository(log: log)
        files = FakeBookFiles(root: dir.appendingPathComponent("container"), log: log)
        let log = self.log
        files.beforeCopy = { log.add("copy") }
        parser = ImportFakeParser(log: log)
        let env = try EpubFixtures.environment(dir)
        let parse = ParseBookUseCase(parsers: parsers ?? [parser], environment: env, crashReporter: .none)
        useCase = ImportBookUseCase(
            files: files, keys: keys, library: library,
            addBook: AddBookToLibraryUseCase(library: library, entitlement: FakeEntitlement(premium: premium)),
            parse: parse,
            maxUnwrappedBytes: 1024 * 1024
        )
        delete = DeleteBookUseCase(library: library, preferences: preferences, files: files, lock: useCase.lock)
    }

    /// A picked file `name` holding `text`.
    func incoming(_ name: String, _ text: String) throws -> URL {
        let folder = dir.appendingPathComponent("incoming", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    /// Fills the library with other books up to `count`.
    func fill(to count: Int) {
        var i = 0
        while library.books.count < count {
            library.put("other-\(i)")
            i += 1
        }
    }
}

@Suite struct ImportBookUseCaseTests {
    private let keyX = contentKey(Data("book x".utf8))

    @Test("a new book is copied, parsed and added")
    func newBook() async throws {
        try await withTempDir { dir in
            let h = try Harness(dir)
            let source = try h.incoming("Book.EPUB", "book x")

            let outcome = try await h.useCase(source, displayName: "Book.EPUB")

            #expect(outcome == .opened(uri: keyX))
            #expect(h.library.books.map(\.uri) == [keyX])
            #expect(h.files.ownedFiles == ["\(keyX).epub"])
            #expect(h.files.tempFiles == [])
            let parsed = try #require(h.parser.sources.first)
            #expect(parsed.fileName == "Book.EPUB")
            #expect(parsed.key == keyX)
            #expect(parsed.file.lastPathComponent == "\(keyX).epub")
            #expect(FileManager.default.fileExists(atPath: source.path), "the picked file is never touched")
        }
    }

    @Test("the same file twice is one card and one file")
    func sameFileTwice() async throws {
        try await withTempDir { dir in
            let h = try Harness(dir)
            let first = try await h.useCase(try h.incoming("a.epub", "book x"), displayName: "a.epub")
            let second = try await h.useCase(try h.incoming("copy of a.epub", "book x"), displayName: "copy of a.epub")

            #expect(first == .opened(uri: keyX))
            #expect(second == .opened(uri: keyX))
            #expect(h.library.books.map(\.uri) == [keyX])
            #expect(h.files.ownedFiles == ["\(keyX).epub"])
            #expect(h.files.tempFiles == [])
            // The second import goes through adopt too: it keeps (and, for real, re-dates) the copy.
            #expect(h.files.adoptions == [.init(key: keyX, keptExisting: false), .init(key: keyX, keptExisting: true)])
        }
    }

    /// An owned copy left by an import the app was killed in (no library row): a new import of
    /// the same file takes it over through adopt, which dates it now, so the orphan sweep that runs
    /// at start-up beside an "Open in" import leaves it alone.
    @Test("an import over an orphan owned copy adopts it")
    func orphanCopyIsAdopted() async throws {
        try await withTempDir { dir in
            let h = try Harness(dir)
            let books = dir.appendingPathComponent("container/books", isDirectory: true)
            try FileManager.default.createDirectory(at: books, withIntermediateDirectories: true)
            try Data("book x".utf8).write(to: books.appendingPathComponent("\(keyX).epub"))

            let outcome = try await h.useCase(try h.incoming("a.epub", "book x"), displayName: "a.epub")

            #expect(outcome == .opened(uri: keyX))
            #expect(h.files.adoptions == [.init(key: keyX, keptExisting: true)])
            #expect(h.library.books.map(\.uri) == [keyX])
            #expect(h.files.ownedFiles == ["\(keyX).epub"])
            #expect(h.files.tempFiles == [])
        }
    }

    /// A wrong-extension import killed after its adopt left `<key>.fb2` of an EPUB: the same bytes
    /// imported again under their right name are kept under that name, not opened as `.fb2`.
    @Test("an orphan owned copy under another extension is replaced, not reused under the new name")
    func orphanCopyWithOtherExtensionIsReplaced() async throws {
        try await withTempDir { dir in
            let h = try Harness(dir)
            let books = dir.appendingPathComponent("container/books", isDirectory: true)
            try FileManager.default.createDirectory(at: books, withIntermediateDirectories: true)
            try Data("book x".utf8).write(to: books.appendingPathComponent("\(keyX).fb2"))

            let outcome = try await h.useCase(try h.incoming("a.epub", "book x"), displayName: "a.epub")

            #expect(outcome == .opened(uri: keyX))
            #expect(h.files.deleted == [keyX])
            #expect(h.files.adoptions == [.init(key: keyX, keptExisting: false)])
            #expect(h.parser.sources.map(\.file.lastPathComponent) == ["\(keyX).epub"])
            #expect(h.files.ownedFiles == ["\(keyX).epub"])
            #expect(h.files.tempFiles == [])
        }
    }

    @Test("a library book's copy under another extension is kept by an import under another name")
    func libraryCopyWithOtherExtensionIsKept() async throws {
        try await withTempDir { dir in
            let h = try Harness(dir)
            _ = try await h.useCase(try h.incoming("a.epub", "book x"), displayName: "a.epub")

            let outcome = try await h.useCase(try h.incoming("a.bin", "book x"), displayName: "a.bin")

            #expect(outcome == .opened(uri: keyX))
            #expect(h.files.deleted == [])
            #expect(h.files.adoptions.last == .init(key: keyX, keptExisting: true))
            #expect(h.files.ownedFiles == ["\(keyX).epub"])
        }
    }

    @Test("two imports of one file at once leave one card")
    func twoAtOnce() async throws {
        try await withTempDir { dir in
            let h = try Harness(dir)
            let gate = Gate()
            h.parser.gate = gate
            let source = try h.incoming("a.epub", "book x")
            let useCase = h.useCase

            let first = Task { try await useCase(source, displayName: "a.epub") }
            await eventually { gate.reached }
            let second = Task { try await useCase(source, displayName: "a.epub") }
            // No signal: the waiter queues in the library's lock from another executor (the use case's
            // lock() hops off its actor) and the lock reports no waiter count (a production seam not added here).
            await settle(.milliseconds(50))
            #expect(h.log.entries == ["copy", "parse"], "the second import waits for the first")
            gate.open()

            #expect(try await first.value == .opened(uri: keyX))
            #expect(try await second.value == .opened(uri: keyX))
            #expect(h.log.entries == ["copy", "parse", "save \(keyX)", "copy", "parse", "save \(keyX)"])
            #expect(h.library.books.map(\.uri) == [keyX])
            #expect(h.files.ownedFiles == ["\(keyX).epub"])
            #expect(h.files.tempFiles == [])
        }
    }

    @Test("at the limit a new file is refused before it is parsed and nothing is kept")
    func limitRefusesNewFile() async throws {
        try await withTempDir { dir in
            let h = try Harness(dir)
            h.fill(to: AddBookToLibraryUseCase.FREE_BOOK_LIMIT)

            let outcome = try await h.useCase(try h.incoming("a.epub", "book x"), displayName: "a.epub")

            #expect(outcome == .limitReached)
            #expect(h.parser.sources.isEmpty)
            #expect(h.library.books.count == AddBookToLibraryUseCase.FREE_BOOK_LIMIT)
            #expect(h.files.ownedFiles == [])
            #expect(h.files.tempFiles == [])
        }
    }

    @Test("at the limit a library book imported again opens")
    func limitReopensLibraryBook() async throws {
        try await withTempDir { dir in
            let h = try Harness(dir)
            _ = try await h.useCase(try h.incoming("a.epub", "book x"), displayName: "a.epub")
            h.fill(to: AddBookToLibraryUseCase.FREE_BOOK_LIMIT)

            // The same file under another name (picked from elsewhere) is the same book.
            let outcome = try await h.useCase(try h.incoming("b.epub", "book x"), displayName: "b.epub")

            #expect(outcome == .opened(uri: keyX))
            #expect(h.parser.sources.count == 2)
            #expect(h.library.books.count == AddBookToLibraryUseCase.FREE_BOOK_LIMIT)
            #expect(h.files.ownedFiles == ["\(keyX).epub"])
        }
    }

    @Test("a removed book imported again needs a free slot")
    func removedNeedsSlot() async throws {
        try await withTempDir { dir in
            let h = try Harness(dir)
            _ = try await h.useCase(try h.incoming("a.epub", "book x"), displayName: "a.epub")
            try await h.library.removeBook(keyX)
            await h.files.deleteFor(keyX)
            h.fill(to: AddBookToLibraryUseCase.FREE_BOOK_LIMIT)

            let outcome = try await h.useCase(try h.incoming("a.epub", "book x"), displayName: "a.epub")

            #expect(outcome == .limitReached)
            #expect(h.parser.sources.count == 1)
            #expect(h.library.removed == [keyX])
            #expect(h.files.ownedFiles == [])
            #expect(h.files.tempFiles == [])
        }
    }

    @Test("a removed book imported again with a free slot is back in the library")
    func removedComesBack() async throws {
        try await withTempDir { dir in
            let h = try Harness(dir)
            _ = try await h.useCase(try h.incoming("a.epub", "book x"), displayName: "a.epub")
            try await h.library.removeBook(keyX)
            await h.files.deleteFor(keyX)

            let outcome = try await h.useCase(try h.incoming("a.epub", "book x"), displayName: "a.epub")

            #expect(outcome == .opened(uri: keyX))
            #expect(h.library.books.map(\.uri) == [keyX])
            #expect(h.library.removed == [])
            #expect(h.files.ownedFiles == ["\(keyX).epub"])
        }
    }

    @Test("a file that fails to parse uses no slot and leaves no file")
    func failedParseLeavesNothing() async throws {
        try await withTempDir { dir in
            let h = try Harness(dir)
            h.parser.failure = FakeFailure("bad book")

            let outcome = try await h.useCase(try h.incoming("a.epub", "book x"), displayName: "a.epub")

            #expect(outcome == .failed(message: "bad book"))
            #expect(h.library.books == [])
            #expect(h.library.removed == [])
            #expect(h.files.ownedFiles == [])
            #expect(h.files.tempFiles == [])
        }
    }

    @Test("a failed parse of a library book keeps its file and row")
    func failedParseKeepsLibraryBook() async throws {
        try await withTempDir { dir in
            let h = try Harness(dir)
            _ = try await h.useCase(try h.incoming("a.epub", "book x"), displayName: "a.epub")
            h.parser.failure = FakeFailure("bad book")

            let outcome = try await h.useCase(try h.incoming("a.epub", "book x"), displayName: "a.epub")

            #expect(outcome == .failed(message: "bad book"))
            #expect(h.library.books.map(\.uri) == [keyX])
            #expect(h.files.ownedFiles == ["\(keyX).epub"])
            #expect(h.files.deleted == [])
            #expect(h.files.tempFiles == [])
            #expect(h.files.adoptions.last == .init(key: keyX, keptExisting: true))
        }
    }

    @Test("a cancelled import leaves nothing and rethrows")
    func cancelled() async throws {
        try await withTempDir { dir in
            let h = try Harness(dir)
            h.library.cancellable = true
            let gate = Gate()
            h.parser.gate = gate
            let source = try h.incoming("a.epub", "book x")
            let useCase = h.useCase

            let task = Task { try await useCase(source, displayName: "a.epub") }
            await eventually { gate.reached }
            task.cancel()
            gate.open()

            await #expect(throws: CancellationError.self) { try await task.value }
            #expect(h.library.books == [])
            #expect(h.files.ownedFiles == [])
            #expect(h.files.tempFiles == [])
        }
    }

    @Test("a cancelled import of a library book keeps its file and row")
    func cancelledLibraryBook() async throws {
        try await withTempDir { dir in
            let h = try Harness(dir)
            h.library.cancellable = true
            _ = try await h.useCase(try h.incoming("a.epub", "book x"), displayName: "a.epub")
            let gate = Gate()
            h.parser.gate = gate
            let source = try h.incoming("b.epub", "book x")
            let useCase = h.useCase

            let task = Task { try await useCase(source, displayName: "b.epub") }
            await eventually { gate.reached }
            task.cancel()
            gate.open()

            await #expect(throws: CancellationError.self) { try await task.value }
            #expect(h.library.books.map(\.uri) == [keyX])
            #expect(h.files.ownedFiles == ["\(keyX).epub"])
            #expect(h.files.deleted == [])
            #expect(h.files.tempFiles == [])
        }
    }

    @Test("an import cancelled while a step fails with an error of its own is still cancelled")
    func cancelledWithOtherError() async throws {
        try await withTempDir { dir in
            let h = try Harness(dir)
            let gate = Gate()
            h.files.beforeCopy = { await gate.wait() }
            h.files.failCopy = FakeFailure("copy cut short")
            let source = try h.incoming("a.epub", "book x")
            let useCase = h.useCase

            let task = Task { try await useCase(source, displayName: "a.epub") }
            await eventually { gate.reached }
            task.cancel()
            gate.open()

            await #expect(throws: CancellationError.self) { try await task.value }
        }
    }

    /// Waits at `gate`, then fails with an error of its own whether or not its task was cancelled
    /// (a parse cut short by the cancel that does not say so).
    private final class FailingAfterGateParser: BookParser, @unchecked Sendable {
        let supportedExtensions = ["epub"]
        let gate = Gate()
        func canParse(fileName: String, mimeType: String, header: Data) -> Bool { true }
        func parse(_ source: BookSource, in env: ParserEnvironment) async throws -> Book {
            await gate.wait()
            throw FakeFailure("parse cut short")
        }
    }

    @Test("an import cancelled while its parse fails with an error of its own is cancelled, reports nothing and leaves no file")
    func cancelledWhileParseFails() async throws {
        try await withTempDir { dir in
            let parser = FailingAfterGateParser()
            let h = try Harness(dir, parsers: [parser])
            let source = try h.incoming("a.epub", "book x")
            let useCase = h.useCase

            let task = Task { try await useCase(source, displayName: "a.epub") }
            await eventually { parser.gate.reached }
            task.cancel()
            parser.gate.open()

            await #expect(throws: CancellationError.self) { try await task.value }
            #expect(h.files.ownedFiles == [])  // the adopted copy goes with the cancel's cleanup
        }
    }

    @Test("a library that cannot save the book fails the import and leaves no file")
    func failedSave() async throws {
        try await withTempDir { dir in
            let h = try Harness(dir)
            h.library.failSave = FakeFailure("disk I/O error")

            let outcome = try await h.useCase(try h.incoming("a.epub", "book x"), displayName: "a.epub")

            #expect(outcome == .failed(message: "disk I/O error"))
            #expect(h.files.ownedFiles == [])
            #expect(h.files.tempFiles == [])
        }
    }

    @Test("a library that cannot say whether it holds the book keeps the files")
    func unknownLibraryKeepsFiles() async throws {
        try await withTempDir { dir in
            // Premium: the limit gate reads no row, so `exists` is asked only by the cleanup.
            let h = try Harness(dir, premium: true)
            h.parser.failure = FakeFailure("bad book")
            h.library.failExists = FakeFailure("database is locked")

            let outcome = try await h.useCase(try h.incoming("a.epub", "book x"), displayName: "a.epub")

            #expect(outcome == .failed(message: "bad book"))
            #expect(h.files.ownedFiles == ["\(keyX).epub"], "the orphan sweep removes it if it is an orphan")
            #expect(h.files.deleted == [])
            #expect(h.files.tempFiles == [])
        }
    }

    @Test("a .fb2.zip with two books fails and leaves no file")
    func fb2ZipWithTwoBooks() async throws {
        try await withTempDir { dir in
            let h = try Harness(dir, parsers: ParseBookUseCase.standardParsers(crashReporter: .none))
            let zip = dir.appendingPathComponent("two.fb2.zip")
            try writeZip(zip, [ZipEntrySpec("one.fb2", "<FictionBook/>"), ZipEntrySpec("two.fb2", "<FictionBook/>")])

            let outcome = try await h.useCase(zip, displayName: "two.fb2.zip")

            #expect(outcome == .failed(message: "This archive doesn't contain a single FB2 book."))
            #expect(h.files.tempFiles == [])
        }
    }

    @Test("a file whose key cannot be read fails with \"Cannot open file\"")
    func unreadableKey() async throws {
        try await withTempDir { dir in
            let h = try Harness(dir)
            h.keys.unreadable = true

            let outcome = try await h.useCase(try h.incoming("a.epub", "book x"), displayName: "a.epub")

            #expect(outcome == .failed(message: "Cannot open file"))
            #expect(h.parser.sources.isEmpty)
            #expect(h.library.books == [])
            #expect(h.files.ownedFiles == [])
            #expect(h.files.tempFiles == [])
        }
    }

    @Test("a .fb2.zip imports as the fb2 inside it, under the fb2's key")
    func fb2Zip() async throws {
        try await withTempDir { dir in
            let h = try Harness(dir, parsers: ParseBookUseCase.standardParsers(crashReporter: .none))
            let fb2 = try Data(contentsOf: fixture("full-features.fb2"))
            let key = contentKey(fb2)
            let zip = dir.appendingPathComponent("Book.FB2.ZIP")
            try writeZip(zip, [ZipEntrySpec("Book.fb2", fb2)])

            let outcome = try await h.useCase(zip, displayName: "Book.FB2.ZIP")

            #expect(outcome == .opened(uri: key))
            #expect(h.library.books.map(\.uri) == [key])
            #expect(h.files.ownedFiles == ["\(key).fb2"])
            #expect(h.files.tempFiles == [])
        }
    }

    /// The file picker offers what the import takes: a new parser's extension is offered by itself.
    @Test("the extensions an import takes are the parsers' and .fb2.zip")
    func fileExtensions() async throws {
        try await withTempDir { dir in
            let standard = try Harness(dir, parsers: ParseBookUseCase.standardParsers(crashReporter: .none))
            #expect(standard.useCase.fileExtensions == ["epub", "fb2", "fb2.xml", "mobi", "prc", "azw", "fb2.zip"])
            let one = try Harness(dir)
            #expect(one.useCase.fileExtensions == ["epub", "fb2.zip"])
        }
    }

    // ── Refused before the copy ─────────────────────────────────────────────

    private static let standardSupported = "Supported: .epub, .fb2, .fb2.xml, .mobi, .prc, .azw"

    @Test("a file no parser accepts is refused without a copy or a key read")
    func refusedBeforeCopy() async throws {
        try await withTempDir { dir in
            let h = try Harness(dir, parsers: ParseBookUseCase.standardParsers(crashReporter: .none))

            let outcome = try await h.useCase(try h.incoming("video.mp4", "not a book at all"), displayName: "video.mp4")

            #expect(outcome == .failed(message: "Unsupported format: video.mp4\n" + Self.standardSupported))
            #expect(h.log.entries == [], "nothing copied, parsed or saved")
            #expect(h.keys.reads == [])
            #expect(h.files.ownedFiles == [])
            #expect(h.files.tempFiles == [])
        }
    }

    @Test("the refusal's message is the parse's own")
    func refusalMessageIsTheParses() async throws {
        try await withTempDir { dir in
            let parsers = ParseBookUseCase.standardParsers(crashReporter: .none)
            let h = try Harness(dir, parsers: parsers)
            let source = try h.incoming("notes.TXT", "plain text")
            let parse = ParseBookUseCase(parsers: parsers, environment: try EpubFixtures.environment(dir), crashReporter: .none)
            guard case .error(let parsed) = try await parse(BookSource(file: source, fileName: "notes.TXT", key: keyX)) else {
                Issue.record("the parse accepted a text file")
                return
            }

            let outcome = try await h.useCase(source, displayName: "notes.TXT")

            #expect(outcome == .failed(message: parsed))
        }
    }

    @Test("a .fb2.zip is still unwrapped first")
    func fb2ZipIsUnwrappedFirst() async throws {
        try await withTempDir { dir in
            let h = try Harness(dir, parsers: ParseBookUseCase.standardParsers(crashReporter: .none))
            let fb2 = try Data(contentsOf: fixture("full-features.fb2"))
            let zip = dir.appendingPathComponent("story.fb2.zip")
            try writeZip(zip, [ZipEntrySpec("story.fb2", fb2)])

            let outcome = try await h.useCase(zip, displayName: "story.fb2.zip")

            #expect(outcome == .opened(uri: contentKey(fb2)))
            #expect(h.log.entries.first == "copy")
        }
    }

    /// A file whose header cannot be read is not judged before the copy: the copy fails with the
    /// real error, before it creates anything.
    @Test("an unreadable source fails cleanly, with its own error")
    func unreadableSource() async throws {
        try await withTempDir { dir in
            let h = try Harness(dir)
            let gone = dir.appendingPathComponent("incoming/gone.epub")
            // What the copy reports for it (the fake copies with `copyItem`).
            let expected: String
            do {
                try FileManager.default.copyItem(at: gone, to: dir.appendingPathComponent("probe"))
                expected = "copied"
            } catch {
                expected = (error as NSError).localizedDescription
            }

            let outcome = try await h.useCase(gone, displayName: "gone.epub")

            #expect(outcome == .failed(message: expected))
            #expect(h.log.entries == ["copy"], "the copy is tried and fails")
            #expect(h.keys.reads == [])
            #expect(h.files.ownedFiles == [])
            #expect(h.files.tempFiles == [])
        }
    }

    @Test("an unreadable file named book.epub does not say Unsupported format")
    func unreadableEpubIsNotUnsupported() async throws {
        try await withTempDir { dir in
            let h = try Harness(dir, parsers: ParseBookUseCase.standardParsers(crashReporter: .none))
            let gone = dir.appendingPathComponent("incoming/book.epub")

            let outcome = try await h.useCase(gone, displayName: "book.epub")

            guard case .failed(let message) = outcome else {
                Issue.record("\(outcome)")
                return
            }
            #expect(!message.hasPrefix("Unsupported format"), "\(message)")
            #expect(h.keys.reads == [])
            #expect(h.files.ownedFiles == [])
            #expect(h.files.tempFiles == [])
        }
    }

    // ── Cancelled before the parse ──────────────────────────────────────────

    @Test("an import cancelled while its key is read is cancelled, not \"Cannot open file\", and leaves nothing")
    func cancelledDuringKeyRead() async throws {
        try await withTempDir { dir in
            let h = try Harness(dir)
            let gate = Gate()
            h.keys.gate = gate
            let source = try h.incoming("a.epub", "book x")
            let useCase = h.useCase

            let task = Task { try await useCase(source, displayName: "a.epub") }
            await eventually { gate.reached }
            task.cancel()

            await #expect(throws: CancellationError.self) { try await task.value }
            #expect(h.log.entries == ["copy"])
            #expect(h.files.ownedFiles == [])
            #expect(h.files.tempFiles == [])
        }
    }

    @Test("an import cancelled before it starts copies nothing")
    func cancelledBeforeStart() async throws {
        try await withTempDir { dir in
            let h = try Harness(dir)
            let source = try h.incoming("a.epub", "book x")
            let useCase = h.useCase

            let task = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                return try await useCase(source, displayName: "a.epub")
            }

            await #expect(throws: CancellationError.self) { try await task.value }
            #expect(h.log.entries == [])
            #expect(h.files.tempFiles == [])
        }
    }

    // ── A delete beside an import (the library's one lock) ──────────────────

    @Test("a delete asked for while the same book is imported again waits for the import; row and file go together", arguments: [false, true])
    func deleteDuringReimport(alsoReadingData: Bool) async throws {
        try await withTempDir { dir in
            let h = try Harness(dir)
            _ = try await h.useCase(try h.incoming("a.epub", "book x"), displayName: "a.epub")
            h.preferences.saveReadingPosition(keyX, ReadingPosition(chapter: 2, paragraph: 1, offset: 0))
            h.preferences.saveProgress(keyX, 0.4)
            let gate = Gate()
            h.parser.gate = gate
            let source = try h.incoming("b.epub", "book x")
            let useCase = h.useCase, delete = h.delete, key = keyX

            let reimport = Task { try await useCase(source, displayName: "b.epub") }
            await eventually { gate.reached }
            let deleting = Task { try await delete.delete(key, alsoReadingData: alsoReadingData) }
            // No signal: the delete queues in the library's lock inside its own unstructured task, and
            // the lock reports no waiter count (a production seam not added here).
            await settle(.milliseconds(50))
            #expect(h.files.deleted == [], "the delete waits while the import parses")
            #expect(h.library.books.map(\.uri) == [keyX])
            gate.open()

            #expect(try await reimport.value == .opened(uri: keyX))
            try await deleting.value
            let row = alsoReadingData ? "row \(keyX)" : "hide \(keyX)"
            #expect(Array(h.log.entries.suffix(4)) == ["parse", "save \(keyX)", row, "files \(keyX)"])
            #expect(h.library.books == [])
            #expect(h.files.ownedFiles == [])
            if alsoReadingData {
                #expect(try await h.library.stored(keyX) == nil)
                #expect(h.preferences.getReadingPosition(keyX) == .START)
                #expect(h.preferences.getProgress(keyX) == nil)
            } else {
                #expect(h.library.removed == [keyX])
                #expect(h.preferences.getProgress(keyX) == 0.4)
            }
        }
    }

    @Test("an add from outside waits for a running import, and a delete waits for both")
    func addAndDeleteQueueBehindImport() async throws {
        try await withTempDir { dir in
            let h = try Harness(dir)
            let addBook = AddBookToLibraryUseCase(library: h.library, entitlement: FakeEntitlement(), lock: h.useCase.lock)
            let gate = Gate()
            h.parser.gate = gate
            let source = try h.incoming("a.epub", "book x")
            let useCase = h.useCase, delete = h.delete, key = keyX
            let other = Book(title: "Y", author: "A", chapters: [], filePath: "other")

            let importing = Task { try await useCase(source, displayName: "a.epub") }
            await eventually { gate.reached }
            let adding = Task { try await addBook.add(other) }
            // No signal (here and below): the add and the delete queue in the library's lock from
            // other executors, and the lock reports no waiter count (a production seam not added here).
            await settle(.milliseconds(20))
            let deleting = Task { try await delete.delete(key, alsoReadingData: true) }
            await settle(.milliseconds(50))
            #expect(h.log.entries == ["copy", "parse"], "the add and the delete wait for the import")
            gate.open()

            #expect(try await importing.value == .opened(uri: keyX))
            #expect(try await adding.value == .added)
            try await deleting.value
            #expect(h.log.entries == ["copy", "parse", "save \(keyX)", "save other", "row \(keyX)", "files \(keyX)"])
        }
    }
}

import Foundation
import Testing
@testable import MirrolitCore
import MirrolitCoreTestSupport

/// What one download call of `ScriptedCatalog` does.
private enum DownloadStep {
    /// Writes the bytes to the file.
    case write(Data)
    /// Throws the error; the file is not created.
    case fail(any Error)
    /// Signals `arrived`, waits until `release` opens, then writes the bytes. Cancelled while it
    /// waits, it throws `CancellationError` (`plainCancellation`) or, as URLSession does,
    /// `URLError(.cancelled)`.
    case hold(arrived: Gate, release: Gate, then: Data, plainCancellation: Bool)
}

/// A catalog whose downloads follow a script, one step per call (a call past the script is an
/// issue). Records every call's book and file. Honours the port: on an error the file does not
/// exist. A search is an issue: the use case never searches.
private final class ScriptedCatalog: CatalogRepository, @unchecked Sendable {
    private let lock = NSLock()
    private var steps: [DownloadStep]
    private var _calls: [(book: CatalogBook, file: URL)] = []

    init(_ steps: [DownloadStep] = []) { self.steps = steps }

    var calls: [(book: CatalogBook, file: URL)] { lock.withLock { _calls } }

    func script(_ more: DownloadStep...) { lock.withLock { steps += more } }

    func search(_ query: String, source: CatalogSource, page: Int) async throws -> CatalogPage {
        Issue.record("the use case searched")
        throw FakeFailure("no search")
    }

    func downloadEpub(_ book: CatalogBook, to file: URL) async throws {
        let step = lock.withLock { () -> DownloadStep? in
            _calls.append((book, file))
            return steps.isEmpty ? nil : steps.removeFirst()
        }
        guard let step else {
            Issue.record("a download the script does not expect")
            throw FakeFailure("unscripted")
        }
        switch step {
        case .write(let data):
            try write(data, to: file)
        case .fail(let error):
            throw error
        case .hold(let arrived, let release, let data, let plainCancellation):
            arrived.open()
            await withTaskCancellationHandler { await release.wait() } onCancel: { release.open() }
            if Task.isCancelled {
                if plainCancellation { throw CancellationError() }
                throw URLError(.cancelled)
            }
            try write(data, to: file)
        }
    }

    private func write(_ data: Data, to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file)
    }
}

/// The real EPUB parser, recording the display name each parse was given.
private final class RecordingEpubParser: BookParser, @unchecked Sendable {
    private let parser = EpubParser(crashReporter: .none)
    private let lock = NSLock()
    private var _fileNames: [String] = []

    var supportedExtensions: [String] { parser.supportedExtensions }
    var fileNames: [String] { lock.withLock { _fileNames } }

    func canParse(fileName: String, mimeType: String, header: Data) -> Bool {
        parser.canParse(fileName: fileName, mimeType: mimeType, header: header)
    }

    func parse(_ source: BookSource, in env: ParserEnvironment) async throws -> Book {
        lock.withLock { _fileNames.append(source.fileName) }
        return try await parser.parse(source, in: env)
    }
}

/// The use case over a real `ImportBookUseCase`, the library fakes and a scripted catalog.
private struct Harness {
    let library = FakeBookLibraryRepository()
    let files: FakeBookFiles
    let keys = FakeBookContentKeys()
    let catalog = ScriptedCatalog()
    let downloads = FakeCatalogDownloads()
    let crash = FakeCrashReporter()
    let parser = RecordingEpubParser()
    let useCase: OpenCatalogBookUseCase

    init(_ dir: URL) throws {
        files = FakeBookFiles(root: dir.appendingPathComponent("container"))
        let addBook = AddBookToLibraryUseCase(library: library, entitlement: FakeEntitlement())
        let parse = ParseBookUseCase(parsers: [parser], environment: try EpubFixtures.environment(dir), crashReporter: .none)
        let importBook = ImportBookUseCase(
            files: files, keys: keys, library: library, addBook: addBook, parse: parse,
            maxUnwrappedBytes: 1024 * 1024
        )
        useCase = OpenCatalogBookUseCase(
            catalog: catalog, downloads: downloads, importBook: importBook, addBook: addBook,
            library: library, files: files, crashReporter: crash
        )
    }

    /// Fills the library with other books up to `count`.
    func fill(to count: Int) {
        var i = 0
        while library.books.count < count {
            library.put("other-\(i)")
            i += 1
        }
    }

    /// Every file the catalog was asked to write was discarded.
    var everyTempDiscarded: Bool {
        let discarded = Set(files.discarded)
        return catalog.calls.allSatisfy { discarded.contains($0.file) }
    }
}

@Suite struct OpenCatalogBookUseCaseTests {
    private static let tinyBytes: Data = try! Data(contentsOf: fixture("tiny.epub"))
    private static let tinyKey = contentKey(tinyBytes)

    private static func gutenberg(_ id: String = "1342", url: String? = nil) -> CatalogBook {
        CatalogBook(
            source: .gutenberg, id: id, title: "Pride and Prejudice", author: "Austen, Jane", languages: ["en"],
            coverUrl: nil, epubUrl: URL(string: url ?? "https://www.gutenberg.org/ebooks/\(id).epub.images")!
        )
    }

    @Test("a book downloads, is in the library, is remembered, and the temp is gone")
    func downloads() async throws {
        try await withTempDir { dir in
            let h = try Harness(dir)
            h.catalog.script(.write(Self.tinyBytes))
            let book = Self.gutenberg()

            let outcome = try await h.useCase(book)

            #expect(outcome == .opened(uri: Self.tinyKey))
            #expect(h.catalog.calls.map(\.book) == [book])
            #expect(h.library.books.map(\.uri) == [Self.tinyKey])
            #expect(h.files.ownedFiles == ["\(Self.tinyKey).epub"])
            #expect(h.downloads.libraryKey(of: book) == Self.tinyKey)
            #expect(h.files.tempFiles == [])
            #expect(h.everyTempDiscarded)
            #expect(h.crash.calls.isEmpty)
        }
    }

    @Test("the second call opens the same uri with no catalog call and touches the book")
    func secondCallOpensWithoutTheNetwork() async throws {
        try await withTempDir { dir in
            let h = try Harness(dir)
            h.catalog.script(.write(Self.tinyBytes))
            let book = Self.gutenberg()
            _ = try await h.useCase(book)
            #expect(h.library.touched == [])

            let second = try await h.useCase(book)

            #expect(second == .opened(uri: Self.tinyKey))
            #expect(h.catalog.calls.count == 1)
            #expect(h.library.touched == [Self.tinyKey])
            #expect(h.library.books.map(\.uri) == [Self.tinyKey])
        }
    }

    @Test("an owned book opens even when its timestamp cannot be written")
    func touchFailureStillOpens() async throws {
        try await withTempDir { dir in
            let h = try Harness(dir)
            h.catalog.script(.write(Self.tinyBytes))
            let book = Self.gutenberg()
            _ = try await h.useCase(book)
            h.library.failTouch = FakeFailure("database is locked")

            let outcome = try await h.useCase(book)

            #expect(outcome == .opened(uri: Self.tinyKey))
            #expect(h.library.touched == [Self.tinyKey])
            #expect(h.catalog.calls.count == 1)
        }
    }

    @Test("a remembered book whose library check fails is a failed download, with nothing fetched")
    func existsFailureIsAFailure() async throws {
        try await withTempDir { dir in
            let h = try Harness(dir)
            h.catalog.script(.write(Self.tinyBytes))
            let book = Self.gutenberg()
            _ = try await h.useCase(book)
            h.library.failExists = FakeFailure("database is locked")

            let outcome = try await h.useCase(book)

            #expect(outcome == .failed(message: "Download failed"))
            #expect(h.catalog.calls.count == 1)
            #expect(h.library.touched == [])
        }
    }

    /// Two taps on one book's row land together: both downloads run and are released at once,
    /// and the import's lock and content key make them one library book.
    @Test("two opens of one book at once give one row, one file, the same key and no temp",
          .timeLimit(.minutes(1)))
    func twoOpensAtOnce() async throws {
        try await withTempDir { dir in
            let h = try Harness(dir)
            let firstArrived = Gate(), secondArrived = Gate(), release = Gate()
            h.catalog.script(
                .hold(arrived: firstArrived, release: release, then: Self.tinyBytes, plainCancellation: true),
                .hold(arrived: secondArrived, release: release, then: Self.tinyBytes, plainCancellation: true)
            )
            let book = Self.gutenberg()

            let first = Task { try await h.useCase(book) }
            let second = Task { try await h.useCase(book) }
            await firstArrived.wait()
            await secondArrived.wait()
            release.open()
            let outcomes = [try await first.value, try await second.value]

            #expect(outcomes == [.opened(uri: Self.tinyKey), .opened(uri: Self.tinyKey)])
            #expect(h.library.books.map(\.uri) == [Self.tinyKey])
            #expect(h.files.ownedFiles == ["\(Self.tinyKey).epub"])
            #expect(h.files.tempFiles == [])
        }
    }

    @Test("a removed book (remembered, not in the library) downloads again")
    func removedBookDownloadsAgain() async throws {
        try await withTempDir { dir in
            let h = try Harness(dir)
            h.catalog.script(.write(Self.tinyBytes), .write(Self.tinyBytes))
            let book = Self.gutenberg()
            _ = try await h.useCase(book)
            try await h.library.removeBook(Self.tinyKey)

            let outcome = try await h.useCase(book)

            #expect(outcome == .opened(uri: Self.tinyKey))
            #expect(h.catalog.calls.count == 2)
            #expect(h.library.touched == [])
            #expect(h.library.books.map(\.uri) == [Self.tinyKey])
            #expect(h.files.tempFiles == [])
        }
    }

    @Test("a removed book needs a free slot: at the limit it is limitReached with no catalog call")
    func removedBookAtTheLimit() async throws {
        try await withTempDir { dir in
            let h = try Harness(dir)
            h.catalog.script(.write(Self.tinyBytes))
            let book = Self.gutenberg()
            _ = try await h.useCase(book)
            try await h.library.removeBook(Self.tinyKey)
            h.fill(to: AddBookToLibraryUseCase.FREE_BOOK_LIMIT)

            let outcome = try await h.useCase(book)

            #expect(outcome == .limitReached)
            #expect(h.catalog.calls.count == 1)
            #expect(h.library.touched == [])
        }
    }

    @Test("at the limit a new book is limitReached with no catalog call")
    func newBookAtTheLimit() async throws {
        try await withTempDir { dir in
            let h = try Harness(dir)
            h.fill(to: AddBookToLibraryUseCase.FREE_BOOK_LIMIT)

            let outcome = try await h.useCase(Self.gutenberg())

            #expect(outcome == .limitReached)
            #expect(h.catalog.calls.isEmpty)
            #expect(h.files.discarded.isEmpty)
            #expect(h.library.books.count == AddBookToLibraryUseCase.FREE_BOOK_LIMIT)
        }
    }

    @Test("at the limit a remembered library book still opens")
    func rememberedBookAtTheLimit() async throws {
        try await withTempDir { dir in
            let h = try Harness(dir)
            h.catalog.script(.write(Self.tinyBytes))
            let book = Self.gutenberg()
            _ = try await h.useCase(book)
            h.fill(to: AddBookToLibraryUseCase.FREE_BOOK_LIMIT)

            let outcome = try await h.useCase(book)

            #expect(outcome == .opened(uri: Self.tinyKey))
            #expect(h.catalog.calls.count == 1)
            #expect(h.library.touched == [Self.tinyKey])
        }
    }

    @Test("the limit reached during the download is the import's limitReached: no row, no file",
          .timeLimit(.minutes(1)))
    func limitReachedDuringTheDownload() async throws {
        try await withTempDir { dir in
            let h = try Harness(dir)
            let arrived = Gate(), release = Gate()
            h.catalog.script(.hold(arrived: arrived, release: release, then: Self.tinyBytes, plainCancellation: true))
            h.fill(to: AddBookToLibraryUseCase.FREE_BOOK_LIMIT - 1)
            let book = Self.gutenberg()
            let open = Task { try await h.useCase(book) }

            await arrived.wait()
            h.library.put("added-in-another-tab")
            release.open()
            let outcome = try await open.value

            #expect(outcome == .limitReached)
            #expect(!h.library.books.map(\.uri).contains(Self.tinyKey))
            #expect(h.files.ownedFiles == [])
            #expect(h.files.tempFiles == [])
            #expect(h.everyTempDiscarded)
            #expect(h.downloads.libraryKey(of: book) == nil)
        }
    }

    @Test("a 5xx is the neutral text and is not reported")
    func unavailableIsNeutralAndNotReported() async throws {
        try await withTempDir { dir in
            let h = try Harness(dir)
            h.catalog.script(.fail(CatalogUnavailableError(source: .gutenberg)))

            let outcome = try await h.useCase(Self.gutenberg())

            #expect(outcome == .failed(message: "This catalog is temporarily unavailable. Try again later."))
            #expect(h.crash.calls.isEmpty)
            #expect(h.library.books.isEmpty)
            #expect(h.files.tempFiles == [])
            #expect(h.everyTempDiscarded)
        }
    }

    @Test("offline is \"No internet connection.\" and is reported once")
    func offlineIsReportedOnce() async throws {
        try await withTempDir { dir in
            let h = try Harness(dir)
            h.catalog.script(.fail(URLError(.notConnectedToInternet)))

            let outcome = try await h.useCase(Self.gutenberg("1342"))

            #expect(outcome == .failed(message: "No internet connection."))
            #expect(h.crash.calls.count == 1)
            let call = try #require(h.crash.calls.first)
            #expect(call.message == "Catalog download failed: 1342")
            #expect((call.error as? URLError)?.code == .notConnectedToInternet)
            #expect(h.library.books.isEmpty)
            #expect(h.everyTempDiscarded)
        }
    }

    @Test("an answer that is no ZIP is said to be a web page: no row, no temp, not reported", arguments: [
        "<html><body>Sign in to the Wi-Fi</body></html>", "", "P", "<PK",
    ])
    func webPageInsteadOfAnEpub(_ body: String) async throws {
        try await withTempDir { dir in
            let h = try Harness(dir)
            h.catalog.script(.write(Data(body.utf8)))
            let book = Self.gutenberg()

            let outcome = try await h.useCase(book)

            #expect(outcome == .failed(message: "The catalog sent a web page instead of the book. Try again later."))
            #expect(h.parser.fileNames == [], "the import never saw it")
            #expect(h.library.books.isEmpty)
            #expect(h.files.ownedFiles == [])
            #expect(h.files.tempFiles == [])
            #expect(h.everyTempDiscarded)
            #expect(h.downloads.libraryKey(of: book) == nil)
            #expect(h.crash.calls.isEmpty)
        }
    }

    @Test("a cancel during the download throws CancellationError, leaves no temp and no row",
          .timeLimit(.minutes(1)), arguments: [true, false])
    func cancelDuringTheDownload(plainCancellation: Bool) async throws {
        try await withTempDir { dir in
            let h = try Harness(dir)
            let arrived = Gate(), release = Gate()
            h.catalog.script(.hold(arrived: arrived, release: release, then: Self.tinyBytes, plainCancellation: plainCancellation))
            let book = Self.gutenberg()
            let open = Task { try await h.useCase(book) }

            await arrived.wait()
            open.cancel()
            let result = await open.result

            #expect(throws: CancellationError.self) { try result.get() }
            #expect(h.library.books.isEmpty)
            #expect(h.files.ownedFiles == [])
            #expect(h.files.tempFiles == [])
            #expect(h.everyTempDiscarded)
            #expect(h.crash.calls.isEmpty)
            #expect(h.downloads.libraryKey(of: book) == nil)
        }
    }

    /// The user's answer of 2026-12-19: a download the system cut is its own outcome.
    @Test("a download the system cut is .cut, and it is not reported")
    func cutDownload() async throws {
        try await withTempDir { dir in
            let h = try Harness(dir)
            h.catalog.script(.fail(CatalogDownloadCutError()))
            let book = Self.gutenberg()

            let outcome = try await h.useCase(book)

            #expect(outcome == .cut)
            #expect(h.crash.calls.isEmpty, "a cut is not reported")
        }
    }

    @Test("the same book from the mirror and from gutenberg.org is one library book")
    func mirrorAndPrimaryAreOneBook() async throws {
        try await withTempDir { dir in
            let h = try Harness(dir)
            h.catalog.script(.write(Self.tinyBytes), .write(Self.tinyBytes))
            let primary = Self.gutenberg("1342")
            let mirror = primary.with(epubUrl: URL(string: "https://gutenberg.pglaf.org/cache/epub/1342/pg1342-images.epub")!)

            let first = try await h.useCase(mirror)
            // Remembered by its list key, not its address: no download.
            let second = try await h.useCase(primary)
            #expect(h.catalog.calls.count == 1)
            // Without the memory, the same bytes are the same library book.
            h.downloads.forgetAll()
            let third = try await h.useCase(primary)

            #expect(first == .opened(uri: Self.tinyKey))
            #expect(second == .opened(uri: Self.tinyKey))
            #expect(third == .opened(uri: Self.tinyKey))
            #expect(h.catalog.calls.map(\.book.epubUrl) == [mirror.epubUrl, primary.epubUrl])
            #expect(h.library.books.map(\.uri) == [Self.tinyKey])
            #expect(h.files.ownedFiles == ["\(Self.tinyKey).epub"])
        }
    }

    // MARK: A source whose books come through the browser (Standard Ebooks)

    private static let emmaPage = URL(string: "https://standardebooks.org/ebooks/jane-austen/emma")!
    private static let emma = CatalogBook(
        source: .standardEbooks, id: "jane-austen/emma", title: "Emma", author: "Jane Austen", languages: ["en"],
        coverUrl: nil, pageUrl: emmaPage
    )

    @Test("a Standard Ebooks book not in the library is its page for the browser: nothing is fetched, the limit is not asked",
          arguments: [0, AddBookToLibraryUseCase.FREE_BOOK_LIMIT])
    func browserBook(othersInTheLibrary: Int) async throws {
        try await withTempDir { dir in
            let h = try Harness(dir)
            h.fill(to: othersInTheLibrary)

            let outcome = try await h.useCase(Self.emma)

            #expect(outcome == .getInBrowser(page: Self.emmaPage))
            #expect(h.catalog.calls.isEmpty)
            #expect(h.files.discarded.isEmpty)
            #expect(h.library.books.count == othersInTheLibrary)
            #expect(h.downloads.libraryKey(of: Self.emma) == nil)
            #expect(h.crash.calls.isEmpty)
        }
    }

    /// Downloaded by an earlier version: its row and its remembered key are all there is.
    @Test("a Standard Ebooks book the library already holds opens under its key, also at the limit, with nothing fetched")
    func ownedBrowserBook() async throws {
        try await withTempDir { dir in
            let h = try Harness(dir)
            h.library.put(Self.tinyKey)
            h.downloads.remember(Self.tinyKey, for: Self.emma)
            h.fill(to: AddBookToLibraryUseCase.FREE_BOOK_LIMIT)

            let outcome = try await h.useCase(Self.emma)

            #expect(outcome == .opened(uri: Self.tinyKey))
            #expect(h.library.touched == [Self.tinyKey])
            #expect(h.catalog.calls.isEmpty)
        }
    }

    @Test("a removed Standard Ebooks book is not owned: its page again")
    func removedBrowserBook() async throws {
        try await withTempDir { dir in
            let h = try Harness(dir)
            h.library.put(Self.tinyKey)
            h.downloads.remember(Self.tinyKey, for: Self.emma)
            try await h.library.removeBook(Self.tinyKey)

            #expect(try await h.useCase(Self.emma) == .getInBrowser(page: Self.emmaPage))
            #expect(h.catalog.calls.isEmpty)
        }
    }

    @Test("the display name is the id with every character outside [A-Za-z0-9._-] replaced by _",
          arguments: [
              ("charles-dickens/the-mystery-of-edwin-drood", "charles-dickens_the-mystery-of-edwin-drood.epub"),
              ("1342", "1342.epub"),
              // One "_" per Unicode scalar, as Java's regex goes by code point: the flag is two.
              ("a b/\u{FC}\u{1F1FA}\u{1F1E6}.X_y-1", "a_b____.X_y-1.epub"),
          ])
    func displayName(id: String, expected: String) async throws {
        try await withTempDir { dir in
            let h = try Harness(dir)
            h.catalog.script(.write(Self.tinyBytes))
            let book = CatalogBook(
                source: .gutenberg, id: id, title: "T", author: "A", languages: [], coverUrl: nil,
                epubUrl: URL(string: "https://example.invalid/x.epub")!
            )

            let outcome = try await h.useCase(book)

            #expect(outcome == .opened(uri: Self.tinyKey))
            #expect(h.parser.fileNames == [expected])
        }
    }
}

import Foundation
import MirrolitCore
import MirrolitCoreTestSupport
import MirrolitData
import Testing
@testable import Mirrolit

// Fakes for the Catalog view model's tests (after the Kotlin test's `FakeCatalogRepository`). Every
// wait is on a signal the test releases, never on the clock.

/// Counts events and lets a test wait until a number of them has happened.
final class Arrivals: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    private var waiters: [(Int, CheckedContinuation<Void, Never>)] = []

    var value: Int { lock.withLock { count } }

    func bump() {
        let ready = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            count += 1
            let ready = waiters.filter { $0.0 <= count }.map(\.1)
            waiters.removeAll { $0.0 <= count }
            return ready
        }
        ready.forEach { $0.resume() }
    }

    /// Returns once `n` events have happened.
    func wait(_ n: Int) async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let now = lock.withLock { () -> Bool in
                if count >= n { return true }
                waiters.append((n, c))
                return false
            }
            if now { c.resume() }
        }
    }
}

/// The debounce's sleep: every call waits until `wake()` or until its task is cancelled (then it
/// throws `CancellationError`, as `Task.sleep` does).
final class FakeSleeper: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [UUID: CheckedContinuation<Void, any Error>] = [:]
    private var cancelledEarly: Set<UUID> = []
    private var _asked: [Duration] = []
    /// Every call, counted once it waits (or, cancelled before it began, once it has thrown).
    let calls = Arrivals()
    /// Also counted on every call (shared with the catalog's searches: which came next).
    let activity: Arrivals?

    init(activity: Arrivals? = nil) { self.activity = activity }

    /// The durations asked for, in order.
    var asked: [Duration] { lock.withLock { _asked } }

    func sleep(_ duration: Duration) async throws {
        let id = UUID()
        lock.withLock { _asked.append(duration) }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, any Error>) in
                let cancelled = lock.withLock { () -> Bool in
                    if cancelledEarly.remove(id) != nil { return true }
                    pending[id] = c
                    return false
                }
                if cancelled { c.resume(throwing: CancellationError()) }
                calls.bump()
                activity?.bump()
            }
        } onCancel: {
            let c = lock.withLock { () -> CheckedContinuation<Void, any Error>? in
                guard let c = pending.removeValue(forKey: id) else {
                    cancelledEarly.insert(id)
                    return nil
                }
                return c
            }
            c?.resume(throwing: CancellationError())
        }
    }

    /// Ends every sleep waiting now.
    func wake() {
        let all = lock.withLock { () -> [CheckedContinuation<Void, any Error>] in
            defer { pending = [:] }
            return Array(pending.values)
        }
        all.forEach { $0.resume() }
    }

    /// How many sleeps are waiting now (not ended, not cancelled).
    var waiting: Int { lock.withLock { pending.count } }
}

/// A catalog in memory. A search answers `listing`, or fails with `searchFailure`; with
/// `holdsSearches` it waits until the test `release`s it. A held search whose task is cancelled
/// does what `onCancel` says: throws `CancellationError`, fails with an error of its own (a call
/// not interrupted by the cancel, Kotlin's `failureAfterCancel`), or ignores it and keeps waiting
/// (an old answer delivered later). A download writes "PK epub <listKey>" to the file, unless it is
/// cancelled (`cancelDownload`) or fails (`downloadFailure`); with `downloadGate` it waits first.
final class FakeCatalogRepository: CatalogRepository, @unchecked Sendable {
    enum OnCancel {
        case cancellation
        case fail(any Error)
        case ignore
    }

    struct Search: Equatable {
        let query: String
        let source: CatalogSource
        let page: Int
    }

    private let lock = NSLock()
    private var _listing: [CatalogBook] = []
    private var _searchFailure: (any Error)?
    private var _holdsSearches = false
    private var _onCancel = OnCancel.cancellation
    private var _searches: [Search] = []
    private var _cancelled: Set<Int> = []
    private var held: [Int: CheckedContinuation<[CatalogBook], any Error>] = [:]
    private var cancelledEarly: Set<Int> = []
    private var _downloads: [CatalogBook] = []
    private var _downloadFailure: (any Error)?
    private var _cancelDownload = false
    private var _downloadedBytes: Data?
    private var _downloadGate: Gate?
    private var _sweepEndedAtDownload: [Bool] = []

    /// Every search asked (its call recorded), every download asked.
    let searchCalls = Arrivals()
    /// Also counted on every search (shared with the sleeper: which came next).
    let activity: Arrivals?

    init(activity: Arrivals? = nil) { self.activity = activity }

    let downloadCalls = Arrivals()
    private var _sweepEnded: (@Sendable () -> Bool)?
    /// Read at each download's start (`sweepEndedAtDownload`).
    var sweepEnded: (@Sendable () -> Bool)? {
        get { lock.withLock { _sweepEnded } }
        set { lock.withLock { _sweepEnded = newValue } }
    }

    var listing: [CatalogBook] {
        get { lock.withLock { _listing } }
        set { lock.withLock { _listing = newValue } }
    }
    var searchFailure: (any Error)? {
        get { lock.withLock { _searchFailure } }
        set { lock.withLock { _searchFailure = newValue } }
    }
    var holdsSearches: Bool {
        get { lock.withLock { _holdsSearches } }
        set { lock.withLock { _holdsSearches = newValue } }
    }
    var onCancel: OnCancel {
        get { lock.withLock { _onCancel } }
        set { lock.withLock { _onCancel = newValue } }
    }
    var downloadFailure: (any Error)? {
        get { lock.withLock { _downloadFailure } }
        set { lock.withLock { _downloadFailure = newValue } }
    }
    /// What every download writes instead of the book's own bytes.
    var downloadedBytes: Data? {
        get { lock.withLock { _downloadedBytes } }
        set { lock.withLock { _downloadedBytes = newValue } }
    }
    var cancelDownload: Bool {
        get { lock.withLock { _cancelDownload } }
        set { lock.withLock { _cancelDownload = newValue } }
    }
    var downloadGate: Gate? {
        get { lock.withLock { _downloadGate } }
        set { lock.withLock { _downloadGate = newValue } }
    }

    var searches: [Search] { lock.withLock { _searches } }
    var queries: [String] { searches.map(\.query) }
    /// The searches (by index) whose task was cancelled while they were held.
    var cancelled: Set<Int> { lock.withLock { _cancelled } }
    /// Held searches neither answered nor cancelled.
    var running: Int { lock.withLock { held.count } }
    var downloads: [CatalogBook] { lock.withLock { _downloads } }
    /// For each download: had the startup sweep ended when it started.
    var sweepEndedAtDownload: [Bool] { lock.withLock { _sweepEndedAtDownload } }

    func search(_ query: String, source: CatalogSource, page: Int) async throws -> CatalogPage {
        let (index, failure, holds, listing) = lock.withLock {
            _searches.append(Search(query: query, source: source, page: page))
            return (_searches.count - 1, _searchFailure, _holdsSearches, _listing)
        }
        // Counted once the search is answered or held: a test that waits for the count may release
        // it at once.
        func counted() {
            searchCalls.bump()
            activity?.bump()
        }
        if let failure {
            counted()
            throw failure
        }
        guard holds else {
            counted()
            return CatalogPage(books: listing, hasNext: false)
        }
        let books = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<[CatalogBook], any Error>) in
                // Cancelled before it was held: as `onCancel` says.
                let early = lock.withLock { () -> (any Error)? in
                    if cancelledEarly.remove(index) != nil {
                        switch _onCancel {
                        case .cancellation: return CancellationError()
                        case .fail(let error): return error
                        case .ignore: break
                        }
                    }
                    held[index] = c
                    return nil
                }
                counted()
                if let early { c.resume(throwing: early) }
            }
        } onCancel: {
            let (c, action) = lock.withLock { () -> (CheckedContinuation<[CatalogBook], any Error>?, OnCancel) in
                _cancelled.insert(index)
                if case .ignore = _onCancel { return (nil, _onCancel) }
                guard let c = held.removeValue(forKey: index) else {
                    cancelledEarly.insert(index)
                    return (nil, _onCancel)
                }
                return (c, _onCancel)
            }
            switch action {
            case .cancellation: c?.resume(throwing: CancellationError())
            case .fail(let error): c?.resume(throwing: error)
            case .ignore: break
            }
        }
        return CatalogPage(books: books, hasNext: false)
    }

    /// Answers held search `index` (with books, or an error).
    func release(_ index: Int, with result: Result<[CatalogBook], any Error>) {
        let c = lock.withLock { held.removeValue(forKey: index) }
        guard let c else {
            Issue.record("search \(index) is not held")
            return
        }
        c.resume(with: result)
    }

    func downloadEpub(_ book: CatalogBook, to file: URL) async throws {
        let gate = lock.withLock { () -> Gate? in
            _downloads.append(book)
            _sweepEndedAtDownload.append(_sweepEnded?() ?? true)
            return _downloadGate
        }
        downloadCalls.bump()
        await gate?.wait()
        if cancelDownload { throw CancellationError() }
        if let downloadFailure { throw downloadFailure }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (downloadedBytes ?? data(book)).write(to: file)
    }
}

/// What the fake catalog's download of `book` holds: any bytes that start as a ZIP does.
private func data(_ book: CatalogBook) -> Data { Data("PK epub \(book.listKey)".utf8) }

/// The system's browser in tests: records the pages asked for and opens none. `available` false: no
/// browser could open them.
@MainActor
final class FakeBrowser {
    private(set) var pages: [URL] = []
    var available = true

    func open(_ page: URL) async -> Bool {
        pages.append(page)
        return available
    }
}

/// A `CatalogViewModel` over a fake catalog and a real `OpenCatalogBookUseCase` (over the library
/// fakes and a real `ImportBookUseCase`), in a per-test temp folder (removed by `close`).
@MainActor
final class CatalogHarness {
    let root: URL
    /// Every debounce sleep and every search, in one count.
    let activity = Arrivals()
    let catalog: FakeCatalogRepository
    let downloads = FakeCatalogDownloads()
    let library = FakeBookLibraryRepository()
    let files: FakeBookFiles
    let entitlement: FakeEntitlement
    let crashReporter = FakeCrashReporter()
    let sleeper: FakeSleeper
    let browser = FakeBrowser()
    /// The app's activity the view model hears (active at start).
    let appActivity = FakeAppActivity()
    /// Which tab is selected: the Catalog, unless the test selects another.
    let tabs = SelectedTab()
    /// The app's notice, on a clock that stands still, and what it said to VoiceOver.
    let notice: TransientNotice
    let noticeClock = TestClock()
    let announced = Announced()
    /// The use case the view model calls (over `wrap(catalog)`).
    let openBook: OpenCatalogBookUseCase
    let viewModel: CatalogViewModel

    /// `wrap`: what the use case and the view model see in place of the fake catalog (the app's
    /// decorator over it, say); the fake itself by default.
    init(
        premium: Bool = false, startupSweep: Task<Void, Never> = Task {},
        wrap: (any CatalogRepository) -> any CatalogRepository = { $0 }
    ) throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("mirrolit-catalog-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        catalog = FakeCatalogRepository(activity: activity)
        sleeper = FakeSleeper(activity: activity)
        files = FakeBookFiles(root: root)
        entitlement = FakeEntitlement(premium: premium)
        let environment = ParserEnvironment(
            filesDir: root.appendingPathComponent("files", isDirectory: true),
            cacheDir: root.appendingPathComponent("cache", isDirectory: true))
        let parse = ParseBookUseCase(parsers: [FakeBookParser()], environment: environment, crashReporter: .none)
        let lock = LibraryLock()
        let addBook = AddBookToLibraryUseCase(library: library, entitlement: entitlement, lock: lock)
        let importBook = ImportBookUseCase(
            files: files, keys: FakeBookContentKeys(), library: library, addBook: addBook, parse: parse,
            maxUnwrappedBytes: environment.textBudget)
        let seen = wrap(catalog)
        let openBook = OpenCatalogBookUseCase(
            catalog: seen, downloads: downloads, importBook: importBook, addBook: addBook,
            library: library, files: files, crashReporter: crashReporter)
        self.openBook = openBook
        let sleeper = sleeper
        tabs.select(.catalog)
        notice = TransientNotice(clock: noticeClock, announce: { [announced] in announced.texts.append($0) })
        viewModel = CatalogViewModel(
            catalog: seen, openBook: openBook, library: library, downloads: downloads,
            openInBrowser: { [browser] in await browser.open($0) }, startupSweep: startupSweep, appActivity: appActivity,
            tabs: tabs, notice: notice,
            sleep: { try await sleeper.sleep($0) })
    }

    /// Fills the library with other books up to `count`.
    func fill(to count: Int) async throws {
        var i = 0
        while try await library.bookCount() < count {
            library.put("other-\(i)")
            i += 1
        }
    }

    /// The library uri a downloaded `book` becomes (the content key of the fake's bytes).
    func uri(of book: CatalogBook) -> String {
        contentKey(data(book))
    }

    /// Starts the first search and waits until it has ended.
    func startAndSettle() async {
        viewModel.start()
        await viewModel.searchTask?.value
    }

    func close() {
        try? FileManager.default.removeItem(at: root)
    }
}

func catalogBook(_ id: String = "1661", source: CatalogSource = .gutenberg) -> CatalogBook {
    CatalogBook(
        source: source, id: id, title: "The Adventures of Sherlock Holmes", author: "Arthur Conan Doyle",
        languages: ["en"], coverUrl: nil,
        epubUrl: URL(string: "https://www.gutenberg.org/ebooks/\(id).epub.images")!)
}

/// A book its source gives only in the browser.
func browserBook(_ id: String = "jane-austen/emma", title: String = "Emma") -> CatalogBook {
    CatalogBook(
        source: .standardEbooks, id: id, title: title, author: "Jane Austen", languages: ["en"], coverUrl: nil,
        pageUrl: URL(string: "https://standardebooks.org/ebooks/\(id)")!)
}

/// The catalog's transport in memory: records every URL asked; `get` answers what `answer` set for
/// that URL, anything else fails as offline; `download` always fails as offline (nothing in these
/// tests downloads through it).
final class FakeCatalogTransport: CatalogTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [URL: Result<Data, any Error>] = [:]
    private var _requested: [URL] = []
    /// Every request, counted.
    let requests = Arrivals()

    /// The URLs asked, in order.
    var requested: [URL] { lock.withLock { _requested } }

    func answer(_ url: URL, with result: Result<Data, any Error>) {
        lock.withLock { answers[url] = result }
    }

    func get(_ url: URL) async throws -> Data {
        let answer = lock.withLock { () -> Result<Data, any Error>? in
            _requested.append(url)
            return answers[url]
        }
        requests.bump()
        guard let answer else { throw URLError(.notConnectedToInternet) }
        return try answer.get()
    }

    func download(_ url: URL, to file: URL) async throws {
        lock.withLock { _requested.append(url) }
        requests.bump()
        throw URLError(.notConnectedToInternet)
    }
}

import Foundation
import MirrolitCore
import Observation

/// What a row's button does with its book (`CatalogViewModel.action(for:)`); `title` is its text.
enum CatalogAction: Equatable {
    /// Opens the book, after a download when it is not in the library yet.
    case read
    /// Opens the book's page in the browser: its source gives the app no file.
    case getInBrowser

    var title: String {
        switch self {
        case .read: "Read"
        case .getInBrowser: "Get in browser"
        }
    }
}

/// The Catalog screen's state and actions. A port of `CatalogViewModel.kt`, with these differences:
/// nothing is fetched in `init` (`start()` runs the first search when the tab first appears); a
/// search's error is a fixed text (`CatalogMessages`); a download waits for the app start's sweep,
/// then `OpenCatalogBookUseCase` fetches and imports it (the limit, the remembered library key and
/// the crash report are its rules); `downloadingKey` is the book's `listKey`, so the same id in two
/// sources is two books.
///
/// A download the system cut (`.cut`) starts again by itself (the user's answer of 2026-12-19): the
/// only download the app starts without a tap — the user asked for this one. Core's
/// `CutDownloadRule` decides, as for the reader's paragraph downloads: cut while the app is away (in
/// the background, asked of `appActivity` when the cut arrives) it waits, and every return
/// (`appActivity`'s became-active) starts it again; a cut that arrives while the app is not away
/// starts it again at once, once per tap, and the next such cut ends it. Waiting, its row is idle
/// and enabled, with no message. A failure or the caller's cancel never starts it again; any Read
/// tap drops it (so it never runs beside the tapped download). The view model hears `appActivity`
/// for its whole life (one for the app's life, made by `AppContainer`).
///
/// A Standard Ebooks book (`CatalogBook.pageUrl`) is never downloaded: one the library holds (downloaded
/// by an earlier version) opens, any other opens its page in the browser (`openInBrowser`). Which of the
/// two a row offers follows the library list, heard for the view model's life, so a book removed
/// meanwhile is right when the reader comes back.
///
/// One search at a time: a newer one (typing, Retry, another source) cancels the one running, and
/// a superseded search writes nothing — neither its list nor its error (Kotlin's `ensureActive()`)
/// — so the list and its label always belong to one finished search.
@MainActor
@Observable
final class CatalogViewModel {
    static let searchDebounce: Duration = .milliseconds(350)

    /// The search field's text (set through `onQueryChange`).
    private(set) var query = ""
    private(set) var selectedSource = CatalogSource.gutenberg
    private(set) var books: [CatalogBook] = []
    private(set) var isLoading = false
    /// A failed search or download, for the banner above the list; `dismissError` clears it.
    private(set) var errorMessage: String?
    /// The book being downloaded (its `listKey`): one download at a time.
    private(set) var downloadingKey: String?
    private(set) var hasSearched = false
    /// The query `books` was loaded for: while a newer search loads or after it fails, not `query`.
    private(set) var listQuery = ""
    /// `errorMessage` is a failed search (the banner offers Retry), not a failed download.
    private(set) var searchFailed = false
    /// The free tier is full: the "Library is full" alert, asked for only while the Catalog is the
    /// selected tab. Asked for under another tab, SwiftUI presents nothing, then or on the return, and as
    /// the value stays true no later limit does either. So a limit reached there waits for the return.
    /// `RootTabs` shows the alert and resets it on dismiss.
    var showLimitReached: Bool {
        get { limitReached && tabs.isSelected(.catalog) }
        set { limitReached = newValue }
    }
    /// The limit was reached and the reader has not dismissed the alert yet.
    private var limitReached = false
    /// The library book the reader opens (navigation); the screen clears it on the way back, and
    /// leaving the tab clears it (`SelectedTab`).
    var openedBook: String?

    /// What the list on screen is: labelled by the query it was loaded for, not the field's text.
    var listLabel: String {
        listQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "POPULAR" : "RESULTS"
    }

    /// The search running or waiting for its debounce (read by the tests).
    @ObservationIgnored private(set) var searchTask: Task<Void, Never>?
    /// Counts the searches asked for: only the latest one writes.
    @ObservationIgnored private var searchGeneration = 0
    @ObservationIgnored private var started = false
    /// Whether a download the system cut starts again (keyed by book).
    @ObservationIgnored private var cutRule = CutDownloadRule<CatalogBook>()
    /// The app's activity: "away" at a cut, the return that starts a waiting cut download again.
    @ObservationIgnored private let appActivity: any AppActivity
    @ObservationIgnored private var activityObservation: AppActivityObservation?
    /// The download running or last run (read by the tests: the automatic restart has no caller).
    @ObservationIgnored private(set) var downloadTask: Task<Void, Never>?

    /// A download's steps, for the tests' seam `onDownloadStep`.
    enum DownloadStep: Equatable {
        /// About to wait for the startup sweep.
        case waitingForSweep
        /// The sweep has ended: the use case is called next.
        case opening
    }

    /// The books the library holds now (their uris), Removed ones not.
    private var libraryUris: Set<String> = []
    /// A tap on a book that is not downloaded is being carried out: a second tap does nothing.
    @ObservationIgnored private var openingBrowserBook = false

    /// Test seam: told each step of a download, on the main actor, in the same turn as the step
    /// (a no-op in the app).
    @ObservationIgnored var onDownloadStep: (DownloadStep) -> Void = { _ in }

    @ObservationIgnored private let catalog: any CatalogRepository
    @ObservationIgnored private let openBook: OpenCatalogBookUseCase
    @ObservationIgnored private let startupSweep: Task<Void, Never>
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private let downloads: any CatalogDownloads
    @ObservationIgnored private let openInBrowser: @MainActor (URL) async -> Bool
    @ObservationIgnored private let tabs: SelectedTab
    @ObservationIgnored private let notice: TransientNotice

    /// `startupSweep`: the app start's orphan sweep; every download waits for it. `appActivity`: the
    /// container's one (heard until the view model is released). `tabs`: which tab is selected.
    /// `library` and `downloads`: which listed books the library holds. `openInBrowser`: opens a page in
    /// the system's browser, false when nothing could (no default: a test must never open one).
    /// `notice`: the app's own, over every tab. `sleep`: the debounce's wait.
    init(
        catalog: any CatalogRepository,
        openBook: OpenCatalogBookUseCase,
        library: any BookLibraryRepository,
        downloads: any CatalogDownloads,
        openInBrowser: @escaping @MainActor (URL) async -> Bool,
        startupSweep: Task<Void, Never>,
        appActivity: any AppActivity,
        tabs: SelectedTab,
        notice: TransientNotice,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.catalog = catalog
        self.openBook = openBook
        self.downloads = downloads
        self.openInBrowser = openInBrowser
        self.startupSweep = startupSweep
        self.appActivity = appActivity
        self.tabs = tabs
        self.notice = notice
        self.sleep = sleep
        tabs.onLeave(.catalog) { [weak self] in self?.openedBook = nil }
        activityObservation = appActivity.observe { [weak self] event in
            // Only a cut while in the background waits, so a return from inactive (no trip to the
            // background) finds nothing to start.
            guard let self, event == .becameActive else { return }
            carryOut(cutRule.handle(.returned))
        }
        Task { [weak self, library] in
            for await list in library.getAllBooks() {
                guard let self else { return }
                self.libraryUris = Set(list.map(\.uri))
            }
        }
    }

    /// What `book`'s button does now.
    func action(for book: CatalogBook) -> CatalogAction {
        guard book.pageUrl != nil else { return .read }
        // Read first, whatever is remembered: a row that never reads it would not hear the library change.
        let uris = libraryUris
        guard let key = downloads.libraryKey(of: book), uris.contains(key) else { return .getInBrowser }
        return .read
    }

    /// The first search, the popular list (Kotlin's `init`); a second call does nothing.
    func start() {
        guard !started else { return }
        started = true
        runSearch("")
    }

    /// Types into the field: the search runs after `searchDebounce`, cancelling the one running.
    func onQueryChange(_ query: String) {
        self.query = query
        let generation = supersedeSearch()
        searchTask = Task { [sleep] in
            do {
                try await sleep(Self.searchDebounce)
            } catch {
                return
            }
            guard generation == searchGeneration else { return }
            await search(query, source: selectedSource, generation: generation)
        }
    }

    /// Switches the catalog source, clearing the current list and re-running the query under it.
    func onSourceSelected(_ source: CatalogSource) {
        guard source != selectedSource else { return }
        selectedSource = source
        books = []
        listQuery = ""
        hasSearched = false
        runSearch(query)
    }

    func retry() {
        runSearch(query)
    }

    private func runSearch(_ query: String) {
        let generation = supersedeSearch()
        let source = selectedSource
        searchTask = Task {
            await search(query, source: source, generation: generation)
        }
    }

    /// Cancels the search running (or waiting) and returns the new search's generation.
    private func supersedeSearch() -> Int {
        searchTask?.cancel()
        searchGeneration += 1
        return searchGeneration
    }

    private func search(_ query: String, source: CatalogSource, generation: Int) async {
        isLoading = true
        errorMessage = nil
        searchFailed = false
        do {
            let page = try await catalog.search(query, source: source, page: 1)
            // Superseded: the state is the newer search's.
            guard generation == searchGeneration else { return }
            books = page.books
            listQuery = query
            isLoading = false
            hasSearched = true
        } catch {
            // Superseded, yet its call failed anyway (a call the cancellation did not stop, or
            // the cancellation itself): its error is not shown over the newer search.
            guard generation == searchGeneration else { return }
            // A list already on screen stays, labelled by its own query (listQuery); the error
            // shows above it, with Retry.
            isLoading = false
            hasSearched = true
            errorMessage = CatalogMessages.text(for: error, .search)
            searchFailed = true
        }
    }

    /// Fetches `book` into the library and opens it, after the app start's sweep; with another tab
    /// selected when the book is ready the app's notice says it is in the library instead, and it does
    /// not open on the return either. Returns nil, and
    /// does nothing, while another download runs. A Read tap drops a cut download still waiting for the
    /// app's return (the reader has chosen again) and starts `book`'s count afresh.
    ///
    /// A book its source gives only in the browser opens from the library or in the browser, with no
    /// downloading state and no wait for the sweep (nothing is imported).
    @discardableResult
    func downloadAndOpen(_ book: CatalogBook) -> Task<Void, Never>? {
        guard downloadingKey == nil else { return nil }
        // "Get in browser" is no new choice of a book to read here: what waits goes on waiting.
        if action(for: book) == .read { cutRule.handle(.forgottenAll) }
        guard book.pageUrl == nil else { return openWithoutDownload(book) }
        cutRule.handle(.tapped(book))
        return download(book)
    }

    private func openWithoutDownload(_ book: CatalogBook) -> Task<Void, Never>? {
        guard !openingBrowserBook else { return nil }
        openingBrowserBook = true
        dismissError()
        return Task { [openBook] in
            // The use case throws only a cancellation: nothing to show.
            if let outcome = try? await openBook(book) { await finish(book, outcome) }
            openingBrowserBook = false
        }
    }

    /// Carries out `cutRule`'s decision. Started again, the row shows the downloading state; waiting
    /// or given up, the row stays idle (as a cancel). No download runs when one starts again: a book
    /// waits only after its own download's `downloadingKey` was cleared, every Read tap (the only
    /// other way a download starts) drops what waits, and a cut not away starts at once.
    private func carryOut(_ decision: CutDownloadRule<CatalogBook>.Decision) {
        guard case .startAgain(let books) = decision else { return }
        books.forEach { download($0) }
    }

    @discardableResult
    private func download(_ book: CatalogBook) -> Task<Void, Never> {
        downloadingKey = book.listKey
        errorMessage = nil
        searchFailed = false
        let task = Task { [startupSweep, openBook] in
            onDownloadStep(.waitingForSweep)
            await startupSweep.value
            onDownloadStep(.opening)
            let outcome: OpenCatalogBookUseCase.Outcome
            do {
                outcome = try await openBook(book)
            } catch {
                // Only a cancellation: nothing to show.
                downloadingKey = nil
                return
            }
            downloadingKey = nil
            await finish(book, outcome)
        }
        downloadTask = task
        return task
    }

    private func finish(_ book: CatalogBook, _ outcome: OpenCatalogBookUseCase.Outcome) async {
        switch outcome {
        case .opened(let uri):
            // Asked now, when the book is ready: the reader may have left the tab, or come back.
            if tabs.isSelected(.catalog) {
                openedBook = uri
            } else {
                notice.showInLibrary(book.title)
            }
        case .getInBrowser(let page):
            if await !openInBrowser(page) { showDownloadError(CatalogMessages.noBrowser) }
        case .limitReached:
            limitReached = true
        case .failed(let message):
            showDownloadError(message)
        case .cut:
            // As a cancel: the row enabled again, no message. `cutRule` decides whether and
            // when it starts again; "away" is the app's phase now.
            carryOut(cutRule.handle(.cut(book, away: appActivity.phase == .background)))
        }
    }

    /// The banner without Retry (that re-runs a search).
    private func showDownloadError(_ message: String) {
        errorMessage = message
        searchFailed = false
    }

    func dismissError() {
        errorMessage = nil
        searchFailed = false
    }
}

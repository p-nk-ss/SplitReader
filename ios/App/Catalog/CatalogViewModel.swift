import Foundation
import MirrolitCore
import Observation

/// The Catalog screen's state and actions. A port of `CatalogViewModel.kt`, with these differences:
/// nothing is fetched in `init` (`start()` runs the first search when the tab first appears); a
/// search's error is a fixed text (`CatalogMessages`); a download waits for the app start's sweep,
/// then `OpenCatalogBookUseCase` fetches and imports it (the limit, the remembered library key and
/// the crash report are its rules); `downloadingKey` is the book's `listKey`, so the same id in two
/// sources is two books.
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
    /// The free tier is full: the "Library is full" alert. The screen resets it on dismiss.
    var showLimitReached = false
    /// The library book the reader opens (navigation); the screen clears it on the way back.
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

    /// A download's steps, for the tests' seam `onDownloadStep`.
    enum DownloadStep: Equatable {
        /// About to wait for the startup sweep.
        case waitingForSweep
        /// The sweep has ended: the use case is called next.
        case opening
    }

    /// Test seam: told each step of a download, on the main actor, in the same turn as the step
    /// (a no-op in the app).
    @ObservationIgnored var onDownloadStep: (DownloadStep) -> Void = { _ in }

    @ObservationIgnored private let catalog: any CatalogRepository
    @ObservationIgnored private let openBook: OpenCatalogBookUseCase
    @ObservationIgnored private let startupSweep: Task<Void, Never>
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void

    /// `startupSweep`: the app start's orphan sweep; every download waits for it. `sleep`: the
    /// debounce's wait.
    init(
        catalog: any CatalogRepository,
        openBook: OpenCatalogBookUseCase,
        startupSweep: Task<Void, Never>,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.catalog = catalog
        self.openBook = openBook
        self.startupSweep = startupSweep
        self.sleep = sleep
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

    /// Fetches `book` into the library and opens it, after the app start's sweep. Returns nil, and
    /// does nothing, while another download runs.
    @discardableResult
    func downloadAndOpen(_ book: CatalogBook) -> Task<Void, Never>? {
        guard downloadingKey == nil else { return nil }
        downloadingKey = book.listKey
        errorMessage = nil
        searchFailed = false
        return Task { [startupSweep, openBook] in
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
            switch outcome {
            case .opened(let uri):
                openedBook = uri
            case .limitReached:
                showLimitReached = true
            case .failed(let message):
                errorMessage = message
                searchFailed = false
            }
        }
    }

    func dismissError() {
        errorMessage = nil
        searchFailed = false
    }
}

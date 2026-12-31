import Foundation
import MirrolitCore
import MirrolitCoreTestSupport
import Testing
@testable import Mirrolit

/// The Catalog's view model over a fake catalog and the real open use case. A port of
/// `CatalogViewModelTest.kt` (without its `localUriFor` tests: iOS remembers the library key
/// instead, pinned by `OpenCatalogBookUseCaseTests`), plus the races of searches and downloads.
/// Nothing waits on the clock: the debounce sleeps on `FakeSleeper`, a slow search or download is
/// held until the test releases it, and a test that waits for such a signal has a time limit.
@MainActor
struct CatalogViewModelTests {
    private let unavailable = "This catalog is temporarily unavailable. Try again later."

    // ── Downloads (Kotlin) ──────────────────────────────────────────────────

    @Test("downloading a genuinely new book at the free-tier limit shows the limit dialog and never downloads")
    func newBookAtTheLimit() async throws {
        let h = try CatalogHarness()
        defer { h.close() }
        try await h.fill(to: AddBookToLibraryUseCase.FREE_BOOK_LIMIT)

        await h.viewModel.downloadAndOpen(catalogBook("84"))?.value

        #expect(h.viewModel.showLimitReached)
        #expect(h.catalog.downloads.isEmpty, "a blocked download must never touch the network/disk")
        #expect(h.viewModel.openedBook == nil)
        #expect(h.viewModel.downloadingKey == nil)
    }

    @Test("premium can add a genuinely new catalog book even at the cap")
    func premiumAtTheCap() async throws {
        let h = try CatalogHarness(premium: true)
        defer { h.close() }
        try await h.fill(to: AddBookToLibraryUseCase.FREE_BOOK_LIMIT)
        let book = catalogBook("84")

        await h.viewModel.downloadAndOpen(book)?.value

        #expect(!h.viewModel.showLimitReached)
        #expect(h.viewModel.openedBook == h.uri(of: book))
        #expect(h.viewModel.downloadingKey == nil)
    }

    @Test("a cancelled download is not an error and is not reported")
    func cancelledDownload() async throws {
        let h = try CatalogHarness()
        defer { h.close() }
        h.catalog.cancelDownload = true

        await h.viewModel.downloadAndOpen(catalogBook())?.value

        #expect(h.catalog.downloads.count == 1)
        #expect(h.viewModel.errorMessage == nil, "cancellation must not show an error")
        #expect(h.viewModel.downloadingKey == nil)
        #expect(h.viewModel.openedBook == nil)
    }

    // M2: an outage is expected, not a crash; it shows the readable message and is not reported.
    @Test("a download from a catalog that is down shows its message and is not reported")
    func downloadFromACatalogThatIsDown() async throws {
        let h = try CatalogHarness()
        defer { h.close() }
        h.catalog.downloadFailure = CatalogUnavailableError(source: .gutenberg)

        await h.viewModel.downloadAndOpen(catalogBook())?.value

        #expect(h.viewModel.errorMessage == unavailable)
        #expect(h.viewModel.downloadingKey == nil)
    }

    @Test("a failed download with a list on screen keeps the list and its message, no retry")
    func failedDownloadKeepsTheList() async throws {
        let h = try CatalogHarness()
        defer { h.close() }
        h.catalog.listing = [catalogBook()]
        h.catalog.downloadFailure = CatalogHTTPError(status: 404)
        await h.startAndSettle()

        await h.viewModel.downloadAndOpen(catalogBook())?.value

        #expect(h.viewModel.errorMessage == "Download failed: HTTP 404")
        #expect(h.viewModel.books.map(\.id) == ["1661"])
        #expect(!h.viewModel.searchFailed, "Retry re-runs the search: not for a download")

        h.viewModel.dismissError()
        #expect(h.viewModel.errorMessage == nil)
    }

    @Test("a download that fails after a failed search shows no search Retry", .timeLimit(.minutes(1)))
    func downloadFailsAfterAFailedSearch() async throws {
        let h = try CatalogHarness()
        defer { h.close() }
        h.catalog.listing = [catalogBook()]
        await h.startAndSettle()
        let gate = Gate()
        h.catalog.downloadGate = gate
        h.catalog.downloadFailure = CatalogHTTPError(status: 404)
        let download = try #require(h.viewModel.downloadAndOpen(catalogBook()))
        await h.catalog.downloadCalls.wait(1)

        // While the slow download runs, a search fails…
        h.catalog.searchFailure = URLError(.timedOut)
        h.viewModel.retry()
        await h.viewModel.searchTask?.value
        #expect(h.viewModel.searchFailed)
        // …then the download fails: its banner must not offer Retry (that would re-run the search).
        gate.open()
        await download.value

        #expect(h.viewModel.errorMessage == "Download failed: HTTP 404")
        #expect(!h.viewModel.searchFailed, "a download error has no search Retry")
    }

    // A web page (a login, a donation or human-check page) sent as the book.
    @Test("a web page instead of the book shows its message, no Retry, and is not reported")
    func webPageInsteadOfTheBook() async throws {
        let h = try CatalogHarness()
        defer { h.close() }
        h.catalog.downloadedBytes = Data("<!DOCTYPE html><html></html>".utf8)

        await h.viewModel.downloadAndOpen(catalogBook())?.value

        #expect(h.viewModel.errorMessage == "The catalog sent a web page instead of the book. Try again later.")
        #expect(!h.viewModel.searchFailed)
        #expect(h.viewModel.openedBook == nil)
        #expect(h.library.books.isEmpty)
        #expect(h.crashReporter.calls.isEmpty)
    }

    // ── Standard Ebooks through the browser ─────────────────────────────────

    @Test("a Standard Ebooks book not in the library opens its page in the browser, also with the library full: nothing is fetched, no spinner, no limit",
          arguments: [0, AddBookToLibraryUseCase.FREE_BOOK_LIMIT])
    func browserBookOpensItsPage(othersInTheLibrary: Int) async throws {
        let h = try CatalogHarness()
        defer { h.close() }
        try await h.fill(to: othersInTheLibrary)
        #expect(h.viewModel.action(for: browserBook()) == .getInBrowser)

        let tap = try #require(h.viewModel.downloadAndOpen(browserBook()))
        #expect(h.viewModel.downloadingKey == nil, "nothing downloads")
        #expect(h.viewModel.downloadAndOpen(browserBook()) == nil, "a second tap at once opens it once")
        await tap.value

        #expect(h.browser.pages == [browserBook().pageUrl])
        #expect(h.catalog.downloads.isEmpty)
        #expect(!h.viewModel.showLimitReached)
        #expect(h.viewModel.errorMessage == nil)
        #expect(h.viewModel.openedBook == nil)

        await h.viewModel.downloadAndOpen(browserBook())?.value
        #expect(h.browser.pages.count == 2, "a later tap opens it again")
    }

    @Test("no browser is a message without Retry; the next tap clears it")
    func noBrowser() async throws {
        let h = try CatalogHarness()
        defer { h.close() }
        h.browser.available = false

        await h.viewModel.downloadAndOpen(browserBook())?.value
        #expect(h.viewModel.errorMessage == "No browser is available to open this page.")
        #expect(!h.viewModel.searchFailed)

        h.browser.available = true
        await h.viewModel.downloadAndOpen(browserBook())?.value
        #expect(h.viewModel.errorMessage == nil)
    }

    @Test("a Standard Ebooks book the library holds is Read and opens with no browser and no catalog call; removed or deleted it is Get in browser, saved again Read",
          .timeLimit(.minutes(1)))
    func ownedBrowserBook() async throws {
        let h = try CatalogHarness()
        defer { h.close() }
        let book = browserBook()
        h.library.put("key-of-emma")
        h.downloads.remember("key-of-emma", for: book)
        await eventually { h.viewModel.action(for: book) == .read }
        #expect(h.viewModel.action(for: browserBook("jane-austen/persuasion")) == .getInBrowser, "another book")

        await h.viewModel.downloadAndOpen(book)?.value
        #expect(h.viewModel.openedBook == "key-of-emma")
        #expect(h.browser.pages.isEmpty)
        #expect(h.catalog.downloads.isEmpty)
        #expect(h.catalog.searches.isEmpty)

        // The reader comes back and removes it in the Library.
        h.viewModel.openedBook = nil
        try await h.library.removeBook("key-of-emma")
        await eventually { h.viewModel.action(for: book) == .getInBrowser }
        await h.viewModel.downloadAndOpen(book)?.value
        #expect(h.viewModel.openedBook == nil)
        #expect(h.browser.pages == [book.pageUrl])

        h.library.put("key-of-emma")
        await eventually { h.viewModel.action(for: book) == .read }
        try await h.library.deleteBook("key-of-emma")
        await eventually { h.viewModel.action(for: book) == .getInBrowser }
    }

    @Test("a book the app downloads is always Read")
    func downloadedBookIsRead() throws {
        let h = try CatalogHarness()
        defer { h.close() }
        #expect(h.viewModel.action(for: catalogBook()) == .read)
    }

    // ── Searches (Kotlin) ───────────────────────────────────────────────────

    @Test("a search cancelled by a newer one shows no error and keeps loading", .timeLimit(.minutes(1)))
    func searchCancelledByANewerOne() async throws {
        let h = try CatalogHarness()
        defer { h.close() }
        h.catalog.holdsSearches = true
        h.viewModel.start() // the default listing, still waiting
        await h.catalog.searchCalls.wait(1)
        let first = h.viewModel.searchTask

        h.viewModel.retry() // a newer search cancels the waiting one
        await h.catalog.searchCalls.wait(2)
        await first?.value

        #expect(h.catalog.queries == ["", ""])
        #expect(h.viewModel.errorMessage == nil, "a cancelled search is not an error")
        #expect(h.viewModel.isLoading, "the newer search is still loading")
        #expect(!h.viewModel.hasSearched, "nothing was searched to completion yet")
        h.catalog.release(1, with: .success([catalogBook()]))
        await h.viewModel.searchTask?.value
        #expect(h.viewModel.books.map(\.id) == ["1661"])
        #expect(!h.viewModel.isLoading)
    }

    // M5: typing cancels the waiting search, and no newer search starts until the debounce ends, so
    // an error written by the cancelled one would stay on screen for the whole debounce.
    @Test("typing while a search is waiting shows no error during the debounce", .timeLimit(.minutes(1)))
    func typingDuringASearch() async throws {
        let h = try CatalogHarness()
        defer { h.close() }
        h.catalog.holdsSearches = true
        h.viewModel.start()
        await h.catalog.searchCalls.wait(1)
        let first = h.viewModel.searchTask

        h.viewModel.onQueryChange("x") // cancels it; the new search waits for the debounce
        await first?.value
        await h.activity.wait(2) // the next event after the first search: a sleep, not a search

        #expect(h.catalog.queries == [""], "no newer search has started yet")
        #expect(h.viewModel.errorMessage == nil, "a cancelled search is not an error")
        #expect(!h.viewModel.hasSearched)
    }

    // M7: a superseded search whose call fails anyway (a call not interrupted by the cancellation)
    // must not write its error over the newer search.
    @Test("a superseded search that then fails shows no error", .timeLimit(.minutes(1)))
    func supersededSearchFails() async throws {
        let h = try CatalogHarness()
        defer { h.close() }
        h.catalog.holdsSearches = true
        h.catalog.onCancel = .fail(URLError(.timedOut))
        h.viewModel.start()
        await h.catalog.searchCalls.wait(1)
        let first = h.viewModel.searchTask

        h.viewModel.onQueryChange("x")
        await first?.value

        #expect(h.viewModel.errorMessage == nil, "a superseded search's failure is not shown")
        #expect(!h.viewModel.searchFailed)
        #expect(!h.viewModel.hasSearched)
    }

    // I-2 (v31 review): the list keeps the label of what it is, and the error (with a Retry, it is
    // a search) is in the state for the banner above the list.
    @Test("a failed search keeps the popular list labelled POPULAR, with its error and a retry", .timeLimit(.minutes(1)))
    func failedSearchKeepsThePopularList() async throws {
        let h = try CatalogHarness()
        defer { h.close() }
        h.catalog.listing = [catalogBook()]
        await h.startAndSettle()
        #expect(h.viewModel.listLabel == "POPULAR")

        h.catalog.searchFailure = CatalogUnavailableError(source: .gutenberg)
        h.viewModel.onQueryChange("dickens")
        let search = h.viewModel.searchTask
        await h.sleeper.calls.wait(1)
        h.sleeper.wake()
        await search?.value

        #expect(h.viewModel.books.map(\.id) == ["1661"])
        #expect(h.viewModel.errorMessage == unavailable)
        #expect(h.viewModel.listLabel == "POPULAR", "the list on screen is still the popular one")
        #expect(h.viewModel.searchFailed, "a failed search offers Retry")

        h.catalog.searchFailure = nil
        h.catalog.listing = [catalogBook("98")]
        h.viewModel.retry()
        await h.viewModel.searchTask?.value
        #expect(h.catalog.queries == ["", "dickens", "dickens"])
        #expect(h.viewModel.books.map(\.id) == ["98"])
        #expect(h.viewModel.listLabel == "RESULTS")
        #expect(h.viewModel.errorMessage == nil)
        #expect(!h.viewModel.searchFailed)
    }

    @Test("while a search is loading the shown list keeps its own label", .timeLimit(.minutes(1)))
    func loadingKeepsTheLabel() async throws {
        let h = try CatalogHarness()
        defer { h.close() }
        h.catalog.listing = [catalogBook()]
        await h.startAndSettle()
        h.catalog.holdsSearches = true

        h.viewModel.onQueryChange("dickens")
        await h.sleeper.calls.wait(1)
        h.sleeper.wake()
        await h.catalog.searchCalls.wait(2)

        #expect(h.viewModel.isLoading)
        #expect(h.viewModel.listLabel == "POPULAR")
    }

    @Test("dismissing a search error clears its retry")
    func dismissingASearchError() async throws {
        let h = try CatalogHarness()
        defer { h.close() }
        h.catalog.listing = [catalogBook()]
        await h.startAndSettle()
        h.catalog.searchFailure = URLError(.timedOut)
        h.viewModel.retry()
        await h.viewModel.searchTask?.value
        #expect(h.viewModel.searchFailed)

        h.viewModel.dismissError()

        #expect(h.viewModel.errorMessage == nil)
        #expect(!h.viewModel.searchFailed)
    }

    // ── Searches race (Review Focus 2) ──────────────────────────────────────

    @Test("typing d, di, dic within the debounce asks the catalog once, for dic", .timeLimit(.minutes(1)))
    func typingAsksOnce() async throws {
        let h = try CatalogHarness()
        defer { h.close() }
        h.viewModel.onSourceSelected(.standardEbooks)
        await h.viewModel.searchTask?.value

        h.viewModel.onQueryChange("d")
        h.viewModel.onQueryChange("di")
        h.viewModel.onQueryChange("dic")
        let search = h.viewModel.searchTask
        await h.sleeper.calls.wait(3)
        #expect(h.sleeper.waiting == 1, "only the last debounce is still waiting")
        h.sleeper.wake()
        await search?.value

        #expect(h.catalog.searches == [
            FakeCatalogRepository.Search(query: "", source: .standardEbooks, page: 1),
            FakeCatalogRepository.Search(query: "dic", source: .standardEbooks, page: 1),
        ], "one search after the debounce, under the source chosen")
        #expect(h.viewModel.query == "dic")
        #expect(h.sleeper.asked.allSatisfy { $0 == CatalogViewModel.searchDebounce })
        #expect(CatalogViewModel.searchDebounce == .milliseconds(350))
        #expect(h.viewModel.listLabel == "RESULTS")
    }

    @Test("switching the source while a search hangs shows the new source's list; the old answer changes nothing", .timeLimit(.minutes(1)))
    func switchingTheSourceDuringASearch() async throws {
        let h = try CatalogHarness()
        defer { h.close() }
        h.catalog.listing = [catalogBook()]
        await h.startAndSettle() // the popular list is on screen
        h.catalog.holdsSearches = true
        h.catalog.onCancel = .ignore
        h.viewModel.retry() // a Gutenberg search hangs
        await h.catalog.searchCalls.wait(2)
        let old = h.viewModel.searchTask

        h.viewModel.onSourceSelected(.standardEbooks)
        #expect(h.viewModel.selectedSource == .standardEbooks)
        #expect(h.viewModel.books.isEmpty, "the other source's list is cleared")
        #expect(!h.viewModel.hasSearched)
        await h.catalog.searchCalls.wait(3)
        #expect(h.catalog.searches == [
            FakeCatalogRepository.Search(query: "", source: .gutenberg, page: 1),
            FakeCatalogRepository.Search(query: "", source: .gutenberg, page: 1),
            FakeCatalogRepository.Search(query: "", source: .standardEbooks, page: 1),
        ])
        let standard = catalogBook("charles-dickens/a-christmas-carol", source: .standardEbooks)
        h.catalog.release(2, with: .success([standard]))
        await h.viewModel.searchTask?.value
        #expect(h.viewModel.books == [standard])

        h.catalog.release(1, with: .success([catalogBook("98")])) // the old answer arrives late
        await old?.value

        #expect(h.viewModel.books == [standard], "the old source's answer must not replace the new list")
        #expect(h.viewModel.listLabel == "POPULAR")
        #expect(!h.viewModel.isLoading)
        #expect(h.viewModel.hasSearched)
    }

    @Test("an old search that fails after the new one succeeded leaves no error", .timeLimit(.minutes(1)))
    func oldSearchFailsLate() async throws {
        let h = try CatalogHarness()
        defer { h.close() }
        h.catalog.holdsSearches = true
        h.catalog.onCancel = .ignore
        h.viewModel.start()
        await h.catalog.searchCalls.wait(1)
        let old = h.viewModel.searchTask
        h.viewModel.retry()
        await h.catalog.searchCalls.wait(2)
        h.catalog.release(1, with: .success([catalogBook("98")]))
        await h.viewModel.searchTask?.value

        h.catalog.release(0, with: .failure(URLError(.timedOut)))
        await old?.value

        #expect(h.viewModel.errorMessage == nil)
        #expect(!h.viewModel.searchFailed)
        #expect(h.viewModel.books.map(\.id) == ["98"])
    }

    @Test("Retry during a search leaves one search running", .timeLimit(.minutes(1)))
    func retryDuringASearch() async throws {
        let h = try CatalogHarness()
        defer { h.close() }
        h.catalog.holdsSearches = true
        h.viewModel.start()
        await h.catalog.searchCalls.wait(1)

        h.viewModel.retry()
        await h.catalog.searchCalls.wait(2)

        #expect(h.catalog.cancelled == [0], "the first search is cancelled")
        #expect(h.catalog.running == 1)
        h.catalog.release(1, with: .success([catalogBook()]))
        await h.viewModel.searchTask?.value
        #expect(h.viewModel.books.map(\.id) == ["1661"])
        #expect(!h.viewModel.isLoading)
    }

    @Test("start twice searches once")
    func startTwice() async throws {
        let h = try CatalogHarness()
        defer { h.close() }

        h.viewModel.start()
        let first = h.viewModel.searchTask
        h.viewModel.start()
        await first?.value
        await h.viewModel.searchTask?.value

        #expect(h.catalog.queries == [""])
        #expect(h.viewModel.hasSearched)
    }

    @Test("before start the catalog is never called")
    func nothingBeforeStart() async throws {
        let h = try CatalogHarness()
        defer { h.close() }

        #expect(h.viewModel.searchTask == nil)
        // A search started by `init` would have reached the catalog once its task has ended.
        await h.viewModel.searchTask?.value
        #expect(h.catalog.searches.isEmpty)
        #expect(!h.viewModel.hasSearched)
    }

    // ── Downloads race (Review Focus 5) ─────────────────────────────────────

    @Test("a second download while one runs returns nil and calls nothing", .timeLimit(.minutes(1)))
    func secondDownloadWhileOneRuns() async throws {
        let h = try CatalogHarness()
        defer { h.close() }
        let gate = Gate()
        h.catalog.downloadGate = gate
        let book = catalogBook()

        let first = try #require(h.viewModel.downloadAndOpen(book))
        #expect(h.viewModel.downloadingKey == "GUTENBERG/1661", "the spinner is the book's, not every book with its id")
        #expect(h.viewModel.downloadAndOpen(catalogBook("1661", source: .standardEbooks)) == nil)
        #expect(h.viewModel.downloadAndOpen(book) == nil)
        await h.catalog.downloadCalls.wait(1)
        gate.open()
        await first.value

        #expect(h.catalog.downloads == [book])
        #expect(h.downloads.lookups.value == 1)
        #expect(h.viewModel.openedBook == h.uri(of: book))
        #expect(h.viewModel.downloadingKey == nil)
    }

    /// The view model reports `waitingForSweep` and, after the sweep, `opening`, each in the same
    /// main-actor turn as the step; the test resumes only after that turn. So with the sweep
    /// still running the test sees exactly `[.waitingForSweep]` — a download that did not wait
    /// would already have reported `.opening` — and nothing has reached the use case.
    @Test("a download during the startup sweep starts only when the sweep ends", .timeLimit(.minutes(1)))
    func downloadWaitsForTheSweep() async throws {
        let sweepGate = Gate()
        let sweepEnded = Flag()
        let h = try CatalogHarness(startupSweep: Task {
            await sweepGate.wait()
            sweepEnded.set()
        })
        defer { h.close() }
        h.catalog.sweepEnded = { sweepEnded.isSet }
        var steps: [CatalogViewModel.DownloadStep] = []
        let stepped = Arrivals()
        h.viewModel.onDownloadStep = { step in
            steps.append(step)
            stepped.bump()
        }
        let book = catalogBook()

        let download = try #require(h.viewModel.downloadAndOpen(book))
        #expect(h.viewModel.downloadingKey == book.listKey)
        await stepped.wait(1)

        #expect(steps == [.waitingForSweep], "the download went on while the sweep was still running")
        #expect(h.downloads.lookups.value == 0, "the use case started before the sweep ended")
        #expect(h.catalog.downloads.isEmpty)

        sweepGate.open()
        await download.value

        #expect(steps == [.waitingForSweep, .opening])
        #expect(h.catalog.downloads == [book])
        #expect(h.catalog.sweepEndedAtDownload == [true])
        #expect(h.viewModel.openedBook == h.uri(of: book))
    }
}

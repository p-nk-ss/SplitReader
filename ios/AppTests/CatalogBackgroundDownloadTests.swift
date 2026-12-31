import Foundation
import MirrolitCore
import MirrolitCoreTestSupport
import Testing
import UIKit
@testable import Mirrolit

/// `BackgroundCatalogRepository` ("Differs from Android" 5): a catalog book download runs inside
/// background work, begun before the first byte is asked and ended once on every path; the system's
/// expiry cuts the download (`.cut`), which Core's `CutDownloadRule` starts again (the app's activity
/// from `FakeAppActivity`); a search begins none. Through the real
/// `OpenCatalogBookUseCase` and `ImportBookUseCase` of `CatalogHarness`. Nothing waits on the clock.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct CatalogBackgroundDownloadTests {
    /// Logs "download <id>" or "search <query>" when the call is asked, then asks the fake catalog.
    struct LoggingCatalog: CatalogRepository {
        let inner: any CatalogRepository
        let log: EventLog

        func search(_ query: String, source: CatalogSource, page: Int) async throws -> CatalogPage {
            log.add("search \(query)")
            return try await inner.search(query, source: source, page: page)
        }

        func downloadEpub(_ book: CatalogBook, to file: URL) async throws {
            log.add("download \(book.id)")
            try await inner.downloadEpub(book, to: file)
        }
    }

    private let name = BackgroundCatalogRepository.workName

    /// A harness whose catalog is the app's decorator over a logging fake, its background work
    /// `RecordingBackgroundWork` on the same log.
    private func recorded(_ log: EventLog) throws -> CatalogHarness {
        try CatalogHarness(wrap: { catalog in
            BackgroundCatalogRepository(
                inner: LoggingCatalog(inner: catalog, log: log), background: RecordingBackgroundWork(log: log))
        })
    }

    /// Every file under the harness's `tmp/` and `books/`.
    private func files(_ h: CatalogHarness) -> [String] {
        ["tmp", "books"].flatMap { dir in
            ((try? FileManager.default.contentsOfDirectory(atPath: h.root.appendingPathComponent(dir).path)) ?? [])
                .map { "\(dir)/\($0)" }
        }
    }

    @Test("a download begins background work before the first byte is asked and ends it once after success")
    func success() async throws {
        let log = EventLog()
        let h = try recorded(log)
        defer { h.close() }
        let book = catalogBook()

        let outcome = try await h.openBook(book)

        #expect(outcome == .opened(uri: h.uri(of: book)))
        #expect(log.all == ["begin \(name)", "download 1661", "end \(name)"])
    }

    @Test("a failed download ends its background work once; the failure reaches the reader")
    func failure() async throws {
        let log = EventLog()
        let h = try recorded(log)
        defer { h.close() }
        h.catalog.downloadFailure = CatalogHTTPError(status: 404)

        let outcome = try await h.openBook(catalogBook())

        #expect(outcome == .failed(message: "Download failed: HTTP 404"))
        #expect(log.all == ["begin \(name)", "download 1661", "threw \(name)"])
    }

    @Test("a download its caller cancels ends its background work once, as a cancel: no file, no row")
    func callerCancels() async throws {
        let log = EventLog()
        let h = try recorded(log)
        defer { h.close() }
        let gate = Gate()
        h.catalog.downloadGate = gate
        let openBook = h.openBook
        let open = Task { try await openBook(catalogBook()) }
        await h.catalog.downloadCalls.wait(1)

        open.cancel()
        // The fake's download ignores the cancel and writes the whole file.
        gate.open()

        await #expect(throws: CancellationError.self) { try await open.value }
        #expect(log.all == ["begin \(name)", "download 1661", "threw \(name)"])
        #expect(try await h.library.bookCount() == 0)
        #expect(files(h).isEmpty, "\(files(h))")
    }

    /// The use case rethrows any error of a cancelled caller as a cancel, so this is pinned here,
    /// on the decorator itself.
    @Test("the decorator: a download its caller cancels throws CancellationError, never a cut")
    func decoratorCallerCancelIsNoCut() async throws {
        let host = FakeHost()
        let fake = FakeCatalogRepository()
        let repository = BackgroundCatalogRepository(inner: fake, background: ApplicationBackgroundWork(host: { host }))
        let gate = Gate()
        fake.downloadGate = gate
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("mirrolit-decorator-\(UUID().uuidString).epub")
        defer { try? FileManager.default.removeItem(at: file) }
        let book = catalogBook()
        let download = Task { try await repository.downloadEpub(book, to: file) }
        await fake.downloadCalls.wait(1)

        download.cancel()
        gate.open()
        let result = await download.result

        #expect(throws: CancellationError.self) { try result.get() }
    }

    /// Background work says who ended it: a `CancellationError` from below while the caller runs on
    /// (no expiry fired) is not taken for the system's cut.
    @Test("the decorator: a CancellationError from below with no expiry is passed on, never a cut")
    func decoratorStrayCancellationIsNoCut() async throws {
        let host = FakeHost()
        let fake = FakeCatalogRepository()
        fake.downloadFailure = CancellationError()
        let repository = BackgroundCatalogRepository(inner: fake, background: ApplicationBackgroundWork(host: { host }))
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("mirrolit-decorator-\(UUID().uuidString).epub")
        defer { try? FileManager.default.removeItem(at: file) }

        let result = await Task { try await repository.downloadEpub(catalogBook(), to: file) }.result

        #expect(throws: CancellationError.self) { try result.get() }
        #expect(host.expirations.count == 1, "inside background work")
    }

    @Test("the system's expiry cuts the download: .cut, no temp file, no row, the task ended once")
    func expiryIsACut() async throws {
        let host = FakeHost()
        let h = try expiring(host)
        defer { h.close() }
        let gate = Gate()
        h.catalog.downloadGate = gate
        let book = catalogBook()
        let openBook = h.openBook
        let open = Task { try await openBook(book) }
        await h.catalog.downloadCalls.wait(1)
        // The background task is begun before the download is asked.
        #expect(host.begun.map(\.name) == [name])
        let expire = try #require(host.expirations.first)

        expire()
        #expect(host.ended == [UIBackgroundTaskIdentifier(rawValue: 1)], "ended before the handler returns")
        // The download finishes anyway (a transport not interrupted by the cancel): still a cut.
        gate.open()

        #expect(try await open.value == .cut)
        #expect(host.ended == [UIBackgroundTaskIdentifier(rawValue: 1)])
        #expect(try await h.library.bookCount() == 0)
        #expect(files(h).isEmpty, "\(files(h))")
        #expect(h.downloads.libraryKey(of: book) == nil)
        #expect(h.crashReporter.calls.isEmpty, "a cut is not reported")
    }

    // The user's answer of 2026-12-19: a download the system cut starts again by itself. Since
    // 2026-12-25 Core's `CutDownloadRule` decides and the view model hears `AppActivity` (a
    // `FakeAppActivity` here): cut while away it waits and every return starts it again; cut while
    // not away it starts again once per tap.

    /// A harness whose catalog is the app's decorator over the fake, its background work the real
    /// `ApplicationBackgroundWork` over `host` (the test plays the system's expiry).
    private func expiring(_ host: FakeHost) throws -> CatalogHarness {
        try CatalogHarness(wrap: { catalog in
            BackgroundCatalogRepository(inner: catalog, background: ApplicationBackgroundWork(host: { host }))
        })
    }

    /// The app goes to the background, as UIKit tells it.
    private func toBackground(_ h: CatalogHarness) {
        h.appActivity.send(.resignedActive, .enteredBackground)
    }

    /// The app becomes active (back from the background, or from inactive); returns the download this
    /// started (the view model's new `downloadTask`), nil when none started.
    private func becameActive(_ h: CatalogHarness) -> Task<Void, Never>? {
        let before = h.viewModel.downloadTask
        h.appActivity.send(.becameActive)
        let after = h.viewModel.downloadTask
        return after == before ? nil : after
    }

    /// Taps Read on `book`, sends the app to the background and lets the system cut that download:
    /// its background task (the first) expires, then the fake finishes it anyway.
    private func readCutInBackground(_ h: CatalogHarness, _ host: FakeHost, _ book: CatalogBook) async throws {
        let gate = Gate()
        h.catalog.downloadGate = gate
        let first = try #require(h.viewModel.downloadAndOpen(book))
        await h.catalog.downloadCalls.wait(1)
        toBackground(h)
        try #require(host.expirations.count == 1)
        host.expirations[0]()
        gate.open()
        await first.value
    }

    @Test("cut in the background, then the return: one restart, its row downloading, and the book opens from the library")
    func cutRestartsOnReturn() async throws {
        let host = FakeHost()
        let h = try expiring(host)
        defer { h.close() }
        let book = catalogBook()
        try await readCutInBackground(h, host, book)

        #expect(h.viewModel.downloadingKey == nil, "the rows are enabled while away: nothing restarts")
        #expect(h.viewModel.errorMessage == nil, "a cut download is not an error")
        #expect(h.catalog.downloads == [book], "nothing restarts while away")

        let second = Gate()
        h.catalog.downloadGate = second
        let restart = try #require(becameActive(h), "the return restarts it")
        #expect(h.viewModel.downloadingKey == book.listKey, "the row shows the downloading state again")
        await h.catalog.downloadCalls.wait(2)
        second.open()
        await restart.value

        #expect(h.viewModel.openedBook == h.uri(of: book), "the restart's book opens")
        toBackground(h)
        #expect(becameActive(h) == nil, "one restart only")
    }

    @Test("cut in the background, started again on the return, ended while another tab is selected: the book is in the library, not open, and the notice says so")
    func cutRestartEndsUnderAnotherTab() async throws {
        let host = FakeHost()
        let h = try expiring(host)
        defer { h.close() }
        let book = catalogBook()
        try await readCutInBackground(h, host, book)

        let second = Gate()
        h.catalog.downloadGate = second
        let restart = try #require(becameActive(h), "the return restarts it")
        await h.catalog.downloadCalls.wait(2)
        h.tabs.select(.words)
        #expect(h.notice.text == nil, "nothing is ready yet")
        second.open()
        await restart.value

        #expect(try await h.library.exists(h.uri(of: book)))
        #expect(h.viewModel.openedBook == nil, "a reader was pushed into a tab that is not selected")
        #expect(h.announced.texts == ["“\(book.title)” is in your library"])
    }

    @Test("cut on two trips to the background in a row: started again after each return, then the book opens")
    func cutOnTwoTrips() async throws {
        let host = FakeHost()
        let h = try expiring(host)
        defer { h.close() }
        let book = catalogBook()
        try await readCutInBackground(h, host, book)

        let second = Gate()
        h.catalog.downloadGate = second
        let restart = try #require(becameActive(h))
        await h.catalog.downloadCalls.wait(2)
        toBackground(h)
        try #require(host.expirations.count == 2)
        host.expirations[1]()
        second.open()
        await restart.value

        #expect(h.viewModel.downloadingKey == nil, "cut again while away: the row idle while it waits")
        #expect(h.viewModel.errorMessage == nil, "a cut restart is not an error")
        #expect(h.viewModel.openedBook == nil)

        h.catalog.downloadGate = nil
        let again = try #require(becameActive(h), "the second return starts it again too")
        await again.value
        #expect(h.catalog.downloads == [book, book, book])
        #expect(h.viewModel.openedBook == h.uri(of: book))
    }

    @Test("a restart whose cut arrives while the app is back gives up: idle row, no message, no third run")
    func restartCutWhileActiveGivesUp() async throws {
        let host = FakeHost()
        let h = try expiring(host)
        defer { h.close() }
        let book = catalogBook()
        let gate = Gate()
        h.catalog.downloadGate = gate
        let first = try #require(h.viewModel.downloadAndOpen(book))
        await h.catalog.downloadCalls.wait(1)
        toBackground(h)
        host.expirations[0]()
        // Back before the cut download's task has ended: the cut arrives while active.
        #expect(becameActive(h) == nil, "nothing waits yet")
        let second = Gate()
        h.catalog.downloadGate = second
        gate.open()
        await first.value
        try #require(h.viewModel.downloadingKey == book.listKey, "started again at once")
        await h.catalog.downloadCalls.wait(2)
        let restart = try #require(h.viewModel.downloadTask)

        // The restart is cut too, its report arriving while the app is active.
        try #require(host.expirations.count == 2)
        host.expirations[1]()
        second.open()
        await restart.value

        #expect(h.viewModel.downloadingKey == nil, "given up: the row idle")
        #expect(h.viewModel.errorMessage == nil, "given up: no message")
        #expect(h.viewModel.downloadTask == restart, "no third run")
        toBackground(h)
        #expect(becameActive(h) == nil, "nothing waits for a return")
        #expect(h.catalog.downloads == [book, book], "two download requests, no third")
    }

    @Test("a return from inactive (Control Centre) starts nothing again; only the return from the background does")
    func returnFromInactiveRestartsNothing() async throws {
        let host = FakeHost()
        let h = try expiring(host)
        defer { h.close() }
        let book = catalogBook()
        try await readCutInBackground(h, host, book)
        let second = Gate()
        h.catalog.downloadGate = second
        let restart = try #require(becameActive(h))
        await h.catalog.downloadCalls.wait(2)

        h.appActivity.send(.resignedActive)
        #expect(becameActive(h) == nil, "a return from inactive starts nothing")
        second.open()
        await restart.value

        #expect(h.catalog.downloads == [book, book])
        #expect(h.viewModel.openedBook == h.uri(of: book))
    }

    @Test("a cut reported while the app is only inactive is not away: started again at once")
    func cutWhileInactiveRestartsAtOnce() async throws {
        let host = FakeHost()
        let h = try expiring(host)
        defer { h.close() }
        let book = catalogBook()
        let gate = Gate()
        h.catalog.downloadGate = gate
        let first = try #require(h.viewModel.downloadAndOpen(book))
        await h.catalog.downloadCalls.wait(1)
        h.appActivity.send(.resignedActive)
        host.expirations[0]()
        h.catalog.downloadGate = nil
        gate.open()
        await first.value

        try #require(h.viewModel.downloadingKey == book.listKey, "started again before any became-active")
        await h.viewModel.downloadTask?.value
        #expect(h.catalog.downloads == [book, book])
    }

    @Test("a download that fails while away (server error, offline) shows its error and never restarts",
          arguments: [
              (CatalogUnavailableError(source: .gutenberg) as any Error, "This catalog is temporarily unavailable. Try again later."),
              (URLError(.notConnectedToInternet) as any Error, "No internet connection."),
          ])
    func failureNeverRestarts(_ failure: any Error, _ shown: String) async throws {
        let host = FakeHost()
        let h = try expiring(host)
        defer { h.close() }
        let book = catalogBook()
        let gate = Gate()
        h.catalog.downloadGate = gate
        h.catalog.downloadFailure = failure
        let first = try #require(h.viewModel.downloadAndOpen(book))
        await h.catalog.downloadCalls.wait(1)
        toBackground(h)
        gate.open()
        await first.value
        #expect(h.viewModel.errorMessage == shown, "the failure's banner, as before")

        #expect(becameActive(h) == nil)
        #expect(h.catalog.downloads == [book])
    }

    @Test("a download its caller cancels never restarts")
    func cancelNeverRestarts() async throws {
        let host = FakeHost()
        let h = try expiring(host)
        defer { h.close() }
        let book = catalogBook()
        let gate = Gate()
        h.catalog.downloadGate = gate
        let first = try #require(h.viewModel.downloadAndOpen(book))
        await h.catalog.downloadCalls.wait(1)
        toBackground(h)
        first.cancel()
        gate.open()
        await first.value

        #expect(becameActive(h) == nil)
        #expect(h.catalog.downloads == [book])
    }

    /// The rule would park any cut it is told of; a download its caller dropped must never reach it
    /// (the use case turns any error of a cancelled caller into the cancel).
    @Test("a cut reported for a download its caller cancelled never waits and never restarts")
    func cancelledCutNeverRestarts() async throws {
        let h = try CatalogHarness()
        defer { h.close() }
        let book = catalogBook()
        let gate = Gate()
        h.catalog.downloadGate = gate
        h.catalog.downloadFailure = CatalogDownloadCutError()
        let first = try #require(h.viewModel.downloadAndOpen(book))
        await h.catalog.downloadCalls.wait(1)
        toBackground(h)
        first.cancel()
        gate.open()
        await first.value

        #expect(h.viewModel.downloadingKey == nil)
        #expect(becameActive(h) == nil, "nothing was parked for the return")
        #expect(h.catalog.downloads == [book])
    }

    @Test("a cut arriving after the app is back restarts at once")
    func cutAfterReturn() async throws {
        let host = FakeHost()
        let h = try expiring(host)
        defer { h.close() }
        let book = catalogBook()
        let gate = Gate()
        h.catalog.downloadGate = gate
        let first = try #require(h.viewModel.downloadAndOpen(book))
        await h.catalog.downloadCalls.wait(1)
        toBackground(h)
        host.expirations[0]()
        // Back before the cut download's task has ended.
        h.appActivity.send(.becameActive)
        gate.open()
        await first.value
        await h.viewModel.downloadTask?.value

        #expect(h.catalog.downloads == [book, book])
    }

    @Test("Read on another book after the cut: that book downloads, the cut one never restarts")
    func anotherReadDropsTheRestart() async throws {
        let host = FakeHost()
        let h = try expiring(host)
        defer { h.close() }
        let book = catalogBook(), other = catalogBook("84")
        try await readCutInBackground(h, host, book)

        let held = Gate()
        h.catalog.downloadGate = held
        let tap = try #require(h.viewModel.downloadAndOpen(other))
        await h.catalog.downloadCalls.wait(2)
        // The tap dropped the cut download: the return starts nothing beside the tapped one.
        let during = becameActive(h)
        #expect(during == nil, "the tap dropped the cut download")
        held.open()
        await tap.value
        await during?.value

        #expect(h.catalog.downloads == [book, other])
    }

    /// Its page opens in the browser: another app comes to the front, and the return is this trip's.
    @Test("Get in browser after the cut: the page opens, and the return still starts the cut download again; a Read of an owned browser book drops it",
          arguments: [false, true])
    func browserTapKeepsTheRestart(owned: Bool) async throws {
        let host = FakeHost()
        let h = try expiring(host)
        defer { h.close() }
        let book = catalogBook(), page = browserBook()
        if owned {
            h.library.put("key-of-emma")
            h.downloads.remember("key-of-emma", for: page)
            await eventually { h.viewModel.action(for: page) == .read }
        }
        try #require(h.viewModel.action(for: page) == (owned ? .read : .getInBrowser))
        try await readCutInBackground(h, host, book)

        h.catalog.downloadGate = nil
        await h.viewModel.downloadAndOpen(page)?.value
        #expect(h.browser.pages == (owned ? [] : [page.pageUrl]))
        let restart = becameActive(h)
        await restart?.value

        #expect((restart == nil) == owned)
        #expect(h.catalog.downloads == (owned ? [book] : [book, book]))
    }

    @Test("Read on the same book after the cut: one download, no duplicate on the return")
    func sameReadNoDuplicate() async throws {
        let host = FakeHost()
        let h = try expiring(host)
        defer { h.close() }
        let book = catalogBook()
        try await readCutInBackground(h, host, book)

        h.catalog.downloadGate = nil
        let tap = try #require(h.viewModel.downloadAndOpen(book), "Read is accepted again")
        await tap.value
        #expect(becameActive(h) == nil, "no second download of it")
    }

    @Test("the book in the library by the return: the restart opens it with no download")
    func inTheLibraryByTheReturn() async throws {
        let host = FakeHost()
        let h = try expiring(host)
        defer { h.close() }
        let book = catalogBook()
        try await readCutInBackground(h, host, book)
        // Fetched and remembered meanwhile by another path (the use case itself, no Read tap).
        h.catalog.downloadGate = nil
        _ = try await h.openBook(book)

        let restart = try #require(becameActive(h))
        await restart.value

        #expect(h.catalog.downloads == [book, book], "no duplicate download")
        #expect(h.viewModel.openedBook == h.uri(of: book))
    }

    @Test("a released view model hears the app's activity no more")
    func releasedViewModelStopsHearing() throws {
        let h = try CatalogHarness()
        defer { h.close() }
        let activity = FakeAppActivity()
        weak var released: CatalogViewModel?
        do {
            let viewModel = CatalogViewModel(
                catalog: h.catalog, openBook: h.openBook, library: h.library, downloads: h.downloads,
                openInBrowser: { _ in false }, startupSweep: Task {}, appActivity: activity,
                tabs: h.tabs, notice: h.notice)
            released = viewModel
            #expect(activity.observerCount == 1)
        }
        #expect(released == nil)
        #expect(activity.observerCount == 0, "its observation ends with it")
    }

    /// Nothing of a browser book is a download: no background work, nothing the cut rule could start again.
    @Test("a Standard Ebooks book begins no background work, and a trip to the browser and back starts nothing")
    func browserBookIsNoDownload() async throws {
        let log = EventLog()
        let h = try recorded(log)
        defer { h.close() }

        await h.viewModel.downloadAndOpen(browserBook())?.value
        h.appActivity.send(.enteredBackground)
        h.appActivity.send(.becameActive)

        #expect(h.browser.pages == [browserBook().pageUrl])
        #expect(log.all.isEmpty, "\(log.all)")
        #expect(h.viewModel.downloadTask == nil)
        #expect(h.viewModel.downloadingKey == nil)
    }

    @Test("a search begins no background work")
    func searchBeginsNone() async throws {
        let log = EventLog()
        let h = try recorded(log)
        defer { h.close() }
        h.catalog.listing = [catalogBook()]

        await h.startAndSettle()

        #expect(h.viewModel.books == [catalogBook()])
        #expect(log.all == ["search "])
    }
}

import Foundation
import MirrolitCore
import Testing
import UIKit
@testable import Mirrolit

/// `BackgroundCatalogRepository` ("Differs from Android" 5): a catalog book download runs inside
/// background work, begun before the first byte is asked and ended once on every path; the system's
/// expiry cuts the download (`.cut`), which starts again once on the app's return; a search begins
/// none. Through the real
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

    // The user's answer of 2026-12-19: a download the system cut in the background starts again by
    // itself, once, when the app returns to the foreground.

    /// A harness whose catalog is the app's decorator over the fake, its background work the real
    /// `ApplicationBackgroundWork` over `host` (the test plays the system's expiry).
    private func expiring(_ host: FakeHost) throws -> CatalogHarness {
        try CatalogHarness(wrap: { catalog in
            BackgroundCatalogRepository(inner: catalog, background: ApplicationBackgroundWork(host: { host }))
        })
    }

    /// Taps Read on `book`, sends the app to the background and lets the system cut that download:
    /// its background task (the first) expires, then the fake finishes it anyway.
    private func readCutInBackground(_ h: CatalogHarness, _ host: FakeHost, _ book: CatalogBook) async throws {
        let gate = Gate()
        h.catalog.downloadGate = gate
        let first = try #require(h.viewModel.downloadAndOpen(book))
        await h.catalog.downloadCalls.wait(1)
        h.viewModel.scenePhaseChanged(active: false)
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

        let second = Gate()
        h.catalog.downloadGate = second
        let restart = try #require(h.viewModel.scenePhaseChanged(active: true), "the return restarts it")
        #expect(h.viewModel.downloadingKey == book.listKey, "the row shows the downloading state again")
        await h.catalog.downloadCalls.wait(2)
        second.open()
        await restart.value

        #expect(h.viewModel.openedBook == h.uri(of: book), "the restart's book opens")
        #expect(h.viewModel.scenePhaseChanged(active: true) == nil, "one restart only")
    }

    @Test("a restart cut again ends as a cut does: idle row, no message, no third run")
    func cutTwice() async throws {
        let host = FakeHost()
        let h = try expiring(host)
        defer { h.close() }
        let book = catalogBook()
        try await readCutInBackground(h, host, book)

        let second = Gate()
        h.catalog.downloadGate = second
        let restart = try #require(h.viewModel.scenePhaseChanged(active: true))
        await h.catalog.downloadCalls.wait(2)
        h.viewModel.scenePhaseChanged(active: false)
        try #require(host.expirations.count == 2)
        host.expirations[1]()
        second.open()
        await restart.value

        #expect(h.viewModel.downloadingKey == nil, "a cut restart ends as a cut: the row idle")
        #expect(h.viewModel.errorMessage == nil, "a cut restart ends as a cut: no message")
        #expect(h.viewModel.cutDownload == nil)
        let third = h.viewModel.scenePhaseChanged(active: true)
        await third?.value
        #expect(third == nil, "no third run")
        #expect(h.catalog.downloads == [book, book], "two download requests, no third")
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
        h.viewModel.scenePhaseChanged(active: false)
        gate.open()
        await first.value
        #expect(h.viewModel.errorMessage == shown, "the failure's banner, as before")

        let restart = h.viewModel.scenePhaseChanged(active: true)
        await restart?.value
        #expect(restart == nil)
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
        h.viewModel.scenePhaseChanged(active: false)
        first.cancel()
        gate.open()
        await first.value

        let restart = h.viewModel.scenePhaseChanged(active: true)
        await restart?.value
        #expect(restart == nil)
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
        h.viewModel.scenePhaseChanged(active: false)
        host.expirations[0]()
        // Back before the cut download's task has ended.
        h.viewModel.scenePhaseChanged(active: true)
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
        let during = h.viewModel.scenePhaseChanged(active: true)
        #expect(during == nil, "the tap dropped the cut download")
        held.open()
        await tap.value
        await during?.value

        #expect(h.catalog.downloads == [book, other])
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
        #expect(h.viewModel.scenePhaseChanged(active: true) == nil, "no second download of it")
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

        let restart = try #require(h.viewModel.scenePhaseChanged(active: true))
        await restart.value

        #expect(h.catalog.downloads == [book, book], "no duplicate download")
        #expect(h.viewModel.openedBook == h.uri(of: book))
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

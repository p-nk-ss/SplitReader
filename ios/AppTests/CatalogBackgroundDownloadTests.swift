import Foundation
import MirrolitCore
import Testing
import UIKit
@testable import Mirrolit

/// `BackgroundCatalogRepository` ("Differs from Android" 5): a catalog book download runs inside
/// background work, begun before the first byte is asked and ended once on every path; the system's
/// expiry ends the download as a cancel does; a search begins none. Through the real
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

    @Test("the system's expiry cancels the download: CancellationError, no temp file, no row, the task ended once")
    func expiryIsACancel() async throws {
        let host = FakeHost()
        let h = try CatalogHarness(wrap: { catalog in
            BackgroundCatalogRepository(inner: catalog, background: ApplicationBackgroundWork(host: { host }))
        })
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
        // The download finishes anyway (a transport not interrupted by the cancel): still a cancel.
        gate.open()

        await #expect(throws: CancellationError.self) { try await open.value }
        #expect(host.ended == [UIBackgroundTaskIdentifier(rawValue: 1)])
        #expect(try await h.library.bookCount() == 0)
        #expect(files(h).isEmpty, "\(files(h))")
        #expect(h.downloads.libraryKey(of: book) == nil)
        #expect(h.crashReporter.calls.isEmpty, "a cancel is not reported")
    }

    @Test("after an expiry the row is enabled again with no error, and the next Read downloads and opens the book")
    func expiryThenReadAgain() async throws {
        let host = FakeHost()
        let h = try CatalogHarness(wrap: { catalog in
            BackgroundCatalogRepository(inner: catalog, background: ApplicationBackgroundWork(host: { host }))
        })
        defer { h.close() }
        let gate = Gate()
        h.catalog.downloadGate = gate
        let book = catalogBook()
        let first = try #require(h.viewModel.downloadAndOpen(book))
        await h.catalog.downloadCalls.wait(1)
        let expire = try #require(host.expirations.first)
        expire()
        gate.open()
        await first.value

        #expect(h.viewModel.downloadingKey == nil, "the rows are enabled again")
        #expect(h.viewModel.errorMessage == nil, "a cut download is not an error")
        #expect(h.viewModel.openedBook == nil)
        #expect(!h.viewModel.showLimitReached)

        let second = try #require(h.viewModel.downloadAndOpen(book), "Read is accepted again")
        await second.value
        #expect(h.viewModel.openedBook == h.uri(of: book))
        #expect(h.catalog.downloads == [book, book])
        #expect(host.ended == [UIBackgroundTaskIdentifier(rawValue: 1), UIBackgroundTaskIdentifier(rawValue: 2)])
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

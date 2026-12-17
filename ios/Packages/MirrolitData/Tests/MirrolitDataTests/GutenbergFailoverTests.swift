import Foundation
import MirrolitCore
import Synchronization
import Testing
@testable import MirrolitData

/// gutenberg.org was down for maintenance (503 + Retry-After) for over a week. The Gutenberg tab
/// ("Open Library") then falls back to Gutendex (metadata) + the gutenberg.pglaf.org mirror (files).
///
/// Ported from `data/catalog/GutenbergFailoverTest.kt` under the Kotlin names (its five Gutendex
/// mapping tests live in Core's `CatalogParsingTests`). No network: the real clients run over one
/// `ScriptedCatalogTransport` scripted per host, and every host starts offline (Kotlin: "absent =
/// connection failure"); the breaker's clock is injected.
@Suite struct GutenbergFailoverTests {

    private static let primaryHost = "www.gutenberg.org"
    private static let fallbackHost = "gutendex.com"
    private static let mirrorHost = "gutenberg.pglaf.org"

    private let transport = ScriptedCatalogTransport()
    private let clock = TestClock()
    private let breaker: GutenbergBreaker
    private let client: FailoverGutenbergClient

    init() {
        breaker = GutenbergBreaker(now: { [clock] in clock.now() })
        client = FailoverGutenbergClient(
            primary: GutenbergCatalogClient(transport: transport),
            fallback: GutendexCatalogClient(transport: transport),
            breaker: breaker
        )
        allHostsOffline()
    }

    // MARK: Answers

    /// Kotlin `UnknownHostException("Unable to resolve host …")`: the URL it names tells the
    /// primary's error from the fallback's.
    private static func offline(_ host: String, _ code: URLError.Code = .cannotFindHost) -> URLError {
        URLError(code, userInfo: [NSURLErrorFailingURLErrorKey: URL(string: "https://\(host)/")!])
    }

    /// Kotlin `hosts.clear()`: no host answers.
    private func allHostsOffline() {
        for host in [Self.primaryHost, Self.fallbackHost, Self.mirrorHost] {
            transport.script(host: host, .failure(Self.offline(host)))
        }
    }

    private static func resource(_ name: String) throws -> ScriptedCatalogTransport.Answer {
        .body(try Data(contentsOf: repoRoot.appendingPathComponent("app/src/test/resources/catalog/\(name)")))
    }

    private static let opdsFeed = """
        <?xml version="1.0" encoding="utf-8"?>
        <feed xmlns="http://www.w3.org/2005/Atom">
          <entry><id>https://www.gutenberg.org/ebooks/1342.opds</id><title>Pride and Prejudice</title>
            <content type="text">Jane Austen</content></entry>
        </feed>
        """
    private static let primaryUp = ScriptedCatalogTransport.Answer.body(Data(opdsFeed.utf8))
    private static let epubBytes = "PK\u{3}\u{4} fake epub"
    private static let fileServer = ScriptedCatalogTransport.Answer.body(Data(epubBytes.utf8))
    private static let catalogDown = "This catalog is temporarily unavailable. Try again later."

    private func requestsTo(_ host: String) -> [URL] {
        transport.requests.filter { $0.host() == host }
    }

    /// Kotlin `requests.clear()`: the requests after `mark` (a count of `transport.requests`).
    private func requests(since mark: Int) -> [URL] {
        Array(transport.requests.dropFirst(mark))
    }

    private static func failureOf(_ body: () async throws -> Void) async -> any Error {
        do { try await body() } catch { return error }
        Issue.record("expected a failure")
        return CancellationError()
    }

    private static func gutenbergBook(_ id: String) -> CatalogBook {
        CatalogBook(
            source: .gutenberg, id: id, title: "T", author: "A", languages: [],
            coverUrl: URL(string: "https://www.gutenberg.org/cache/epub/\(id)/pg\(id).cover.medium.jpg"),
            epubUrl: URL(string: "https://www.gutenberg.org/ebooks/\(id).epub.images")!
        )
    }

    /// Kotlin `copy(id = …, epubUrl = …)`.
    private static func copy(_ book: CatalogBook, id: String, epubUrl: URL) -> CatalogBook {
        CatalogBook(
            source: book.source, id: id, title: book.title, author: book.author,
            languages: book.languages, coverUrl: book.coverUrl, epubUrl: epubUrl
        )
    }

    private static func titles(_ page: CatalogPage) -> [String] { page.books.map(\.title) }

    private static func queryItem(_ name: String, of url: URL) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
    }

    /// Downloads `book` into a fresh temporary file and returns the file's text (Kotlin returns the file).
    private func download(_ book: CatalogBook) async throws -> String {
        try await withTempDir { dir in
            let file = dir.appendingPathComponent("book.epub")
            try await client.downloadEpub(book, to: file)
            return try String(contentsOf: file, encoding: .utf8)
        }
    }

    // MARK: Search fallback

    @Test("a search answered 503 by gutenberg_org is answered from Gutendex")
    func aSearch503IsAnsweredFromGutendex() async throws {
        transport.script(host: Self.primaryHost, .status(503))
        transport.script(host: Self.fallbackHost, try Self.resource("gutendex-search-dickens.json"))

        let page = try await client.search("dickens", page: 1)

        #expect(page.books.first?.title == "A Tale of Two Cities")
        let fallbackAsks = requestsTo(Self.fallbackHost)
        #expect(fallbackAsks.count == 1)
        guard let asked = fallbackAsks.first else { return } // the count above has failed
        #expect(asked.path(percentEncoded: true) == "/books/")
        #expect(Self.queryItem("search", of: asked) == "dickens")
        #expect(Self.queryItem("page", of: asked) == "1")
    }

    @Test("the popular list falls back to Gutendex without a search parameter")
    func thePopularListFallsBackWithoutASearchParameter() async throws {
        transport.script(host: Self.primaryHost, .status(503))
        transport.script(host: Self.fallbackHost, try Self.resource("gutendex-popular.json"))

        let page = try await client.search("", page: 1)

        #expect(page.books.first?.title == "Pride and Prejudice")
        let fallbackAsks = requestsTo(Self.fallbackHost)
        #expect(fallbackAsks.count == 1)
        guard let asked = fallbackAsks.first else { return } // the count above has failed
        #expect(Self.queryItem("search", of: asked) == nil)
        #expect(Self.queryItem("page", of: asked) == "1")
    }

    @Test("a connection failure to gutenberg_org falls back to Gutendex")
    func aConnectionFailureFallsBack() async throws {
        transport.script(host: Self.primaryHost, .failure(URLError(.timedOut)))
        transport.script(host: Self.fallbackHost, try Self.resource("gutendex-search-dickens.json"))

        #expect(try await client.search("dickens", page: 1).books.first?.title == "A Tale of Two Cities")
    }

    @Test("a refused connection to gutenberg_org falls back to Gutendex")
    func aRefusedConnectionFallsBack() async throws {
        transport.script(host: Self.primaryHost, .failure(URLError(.cannotConnectToHost)))
        transport.script(host: Self.fallbackHost, try Self.resource("gutendex-search-dickens.json"))

        #expect(try await client.search("dickens", page: 1).books.first?.title == "A Tale of Two Cities")
    }

    @Test("a 404 from gutenberg_org is not a reason to fall back")
    func a404IsNotAReasonToFallBack() async throws {
        transport.script(host: Self.primaryHost, .status(404))
        transport.script(host: Self.fallbackHost, try Self.resource("gutendex-search-dickens.json"))

        let e = await Self.failureOf { _ = try await client.search("dickens", page: 1) }

        #expect(!(e is CatalogUnavailableError), "\(e)")
        #expect(e as? CatalogHTTPError == CatalogHTTPError(status: 404), "\(e)")
        #expect(requestsTo(Self.fallbackHost) == [])
    }

    // MARK: Circuit breaker

    @Test("after a primary failure every search uses Gutendex for 10 minutes, then gutenberg_org again")
    func theBreakerHoldsGutendexForTenMinutes() async throws {
        transport.script(host: Self.primaryHost, .status(503))
        transport.script(host: Self.fallbackHost, try Self.resource("gutendex-search-dickens.json"))
        _ = try await client.search("dickens", page: 1)
        #expect(requestsTo(Self.primaryHost).count == 1)

        // gutenberg.org is back, but the breaker keeps one backend for 10 minutes.
        transport.script(host: Self.primaryHost, Self.primaryUp)
        clock.advance(by: .seconds(600) - .milliseconds(1))
        #expect(try await client.search("dickens", page: 2).books.first?.title == "A Tale of Two Cities")
        #expect(requestsTo(Self.primaryHost).count == 1, "not asked again inside 10 min")

        clock.advance(by: .milliseconds(1))
        #expect(Self.titles(try await client.search("austen", page: 1)) == ["Pride and Prejudice"])
        #expect(requestsTo(Self.primaryHost).count == 2)
        #expect(requestsTo(Self.fallbackHost).count == 2)
    }

    // MARK: Both down

    @Test("gutenberg_org 503 and Gutendex 503 is the neutral catalog-unavailable error")
    func both503IsTheNeutralError() async throws {
        transport.script(host: Self.primaryHost, .status(503))
        transport.script(host: Self.fallbackHost, .status(503))

        let e = await Self.failureOf { _ = try await client.search("dickens", page: 1) }

        #expect(e as? CatalogUnavailableError == CatalogUnavailableError(source: .gutenberg), "\(e)")
        #expect(CatalogMessages.text(for: e, .search) == Self.catalogDown)
        #expect(
            [requestsTo(Self.primaryHost).count, requestsTo(Self.fallbackHost).count] as [Int] == [1, 1],
            "one try each, no retries"
        )
    }

    @Test("gutenberg_org 503 and Gutendex unreachable is the neutral catalog-unavailable error")
    func primary503AndGutendexUnreachableIsTheNeutralError() async throws {
        transport.script(host: Self.primaryHost, .status(503))
        transport.script(host: Self.fallbackHost, .failure(URLError(.timedOut)))

        let e = await Self.failureOf { _ = try await client.search("dickens", page: 1) }
        #expect(e as? CatalogUnavailableError == CatalogUnavailableError(source: .gutenberg), "\(e)")

        // gutenberg.org did answer (503): the device is online and the breaker is open.
        transport.script(host: Self.fallbackHost, try Self.resource("gutendex-search-dickens.json"))
        _ = try await client.search("dickens", page: 1)
        #expect(requestsTo(Self.primaryHost).count == 1, "gutenberg.org not asked again")
    }

    @Test("with no network at all the search keeps its network error")
    func withNoNetworkTheSearchKeepsItsNetworkError() async throws {
        // Neither host answers: the device is offline.
        let e = await Self.failureOf { _ = try await client.search("dickens", page: 1) }

        let urlError = try #require(e as? URLError, "\(e)")
        #expect(urlError.code == .cannotFindHost)
        #expect(urlError.failingURL?.host() == Self.primaryHost)
    }

    @Test("being offline does not hold the tab on Gutendex once the network is back")
    func beingOfflineDoesNotHoldTheTabOnGutendex() async throws {
        _ = await Self.failureOf { _ = try await client.search("dickens", page: 1) }
        transport.script(host: Self.primaryHost, Self.primaryUp)
        transport.script(host: Self.fallbackHost, try Self.resource("gutendex-search-dickens.json"))

        #expect(Self.titles(try await client.search("austen", page: 1)) == ["Pride and Prejudice"])
    }

    @Test("while the breaker is open an offline search keeps its network error")
    func whileOpenAnOfflineSearchKeepsItsNetworkError() async throws {
        transport.script(host: Self.primaryHost, .status(503))
        transport.script(host: Self.fallbackHost, try Self.resource("gutendex-search-dickens.json"))
        _ = try await client.search("dickens", page: 1)
        allHostsOffline() // aeroplane mode

        let e = await Self.failureOf { _ = try await client.search("dracula", page: 1) }

        let urlError = try #require(e as? URLError, "\(e)")
        #expect(urlError.code == .cannotFindHost)
    }

    @Test("while the breaker is open a Gutendex 503 is the neutral catalog-unavailable error")
    func whileOpenAGutendex503IsTheNeutralError() async throws {
        transport.script(host: Self.primaryHost, .status(503))
        transport.script(host: Self.fallbackHost, try Self.resource("gutendex-search-dickens.json"))
        _ = try await client.search("dickens", page: 1)
        transport.script(host: Self.fallbackHost, .status(503))

        let e = await Self.failureOf { _ = try await client.search("dracula", page: 1) }

        #expect(e as? CatalogUnavailableError == CatalogUnavailableError(source: .gutenberg), "\(e)")
    }

    // MARK: Downloads

    @Test("a download answered 503 by gutenberg_org is fetched once from the mirror")
    func aDownload503IsFetchedOnceFromTheMirror() async throws {
        transport.script(host: Self.primaryHost, .status(503))
        transport.script(host: Self.mirrorHost, Self.fileServer)
        let book = Self.gutenbergBook("9990001")

        // Kotlin also compares the returned uri with `localUriFor`: iOS has no catalog folder
        // (the plan's "Differs from Android" 1); the caller's file holds the book.
        #expect(try await download(book) == Self.epubBytes)
        #expect(
            requestsTo(Self.mirrorHost).map(\.absoluteString)
                == ["https://gutenberg.pglaf.org/cache/epub/9990001/pg9990001-images.epub"]
        )
    }

    @Test("a download that cannot reach gutenberg_org is fetched from the mirror")
    func aDownloadThatCannotReachThePrimaryIsFetchedFromTheMirror() async throws {
        transport.script(host: Self.primaryHost, .failure(URLError(.cannotConnectToHost)))
        transport.script(host: Self.mirrorHost, Self.fileServer)

        #expect(try await download(Self.gutenbergBook("9990002")) == Self.epubBytes)
    }

    // M-6: where a download goes is decided by the breaker, not by which backend listed the book.
    @Test("a book listed from Gutendex downloads from gutenberg_org once the breaker is closed")
    func aGutendexBookDownloadsFromThePrimaryOnceTheBreakerIsClosed() async throws {
        transport.script(host: Self.primaryHost, .status(503))
        transport.script(host: Self.fallbackHost, try Self.resource("gutendex-search-dickens.json"))
        transport.script(host: Self.mirrorHost, Self.fileServer)
        let listed = try #require(try await client.search("dickens", page: 1).books.first)
        let book = Self.copy(listed, id: "9990098", epubUrl: GutendexAnswer.mirrorEpubURL(id: "9990098"))
        clock.advance(by: .seconds(60 * 60)) // breaker closed again
        transport.script(host: Self.primaryHost, Self.fileServer)
        let mark = transport.requests.count

        _ = try await download(book)

        #expect(requests(since: mark).map(\.absoluteString) == ["https://www.gutenberg.org/ebooks/9990098.epub.images"])
    }

    @Test("a book listed from Gutendex goes to the mirror when gutenberg_org fails again")
    func aGutendexBookGoesToTheMirrorWhenThePrimaryFailsAgain() async throws {
        transport.script(host: Self.primaryHost, .status(503))
        transport.script(host: Self.mirrorHost, Self.fileServer)

        _ = try await download(Self.copy(
            Self.gutenbergBook("9990097"), id: "9990097", epubUrl: GutendexAnswer.mirrorEpubURL(id: "9990097")))

        #expect(transport.requests.map { $0.host() } == [Self.primaryHost, Self.mirrorHost])
    }

    @Test("while the breaker is open a book listed from Gutendex downloads from the mirror")
    func whileOpenAGutendexBookDownloadsFromTheMirror() async throws {
        let mark = try await openBreaker()
        transport.script(host: Self.mirrorHost, Self.fileServer)

        _ = try await download(Self.copy(
            Self.gutenbergBook("9990096"), id: "9990096", epubUrl: GutendexAnswer.mirrorEpubURL(id: "9990096")))

        #expect(requests(since: mark).map { $0.host() } == [Self.mirrorHost])
    }

    @Test("while the breaker is open a download goes straight to the mirror")
    func whileOpenADownloadGoesStraightToTheMirror() async throws {
        transport.script(host: Self.primaryHost, .status(503))
        transport.script(host: Self.fallbackHost, try Self.resource("gutendex-search-dickens.json"))
        transport.script(host: Self.mirrorHost, Self.fileServer)
        _ = try await client.search("dickens", page: 1)
        let mark = transport.requests.count

        _ = try await download(Self.gutenbergBook("9990003"))

        #expect(requests(since: mark).map { $0.host() } == [Self.mirrorHost])
    }

    @Test("a download answered 404 by gutenberg_org is not retried on the mirror")
    func aDownload404IsNotRetriedOnTheMirror() async throws {
        transport.script(host: Self.primaryHost, .status(404))
        transport.script(host: Self.mirrorHost, Self.fileServer)

        let e = await Self.failureOf { _ = try await download(Self.gutenbergBook("9990404")) }

        #expect(e as? CatalogHTTPError == CatalogHTTPError(status: 404), "\(e)")
        #expect(CatalogMessages.text(for: e, .download) == "Download failed: HTTP 404")
        #expect(requestsTo(Self.mirrorHost) == [])
    }

    @Test("a download with gutenberg_org and the mirror both 503 is the neutral error")
    func aDownloadWithBoth503IsTheNeutralError() async throws {
        transport.script(host: Self.primaryHost, .status(503))
        transport.script(host: Self.mirrorHost, .status(503))

        let e = await Self.failureOf { _ = try await download(Self.gutenbergBook("9990503")) }

        #expect(e as? CatalogUnavailableError == CatalogUnavailableError(source: .gutenberg), "\(e)")
        #expect(requestsTo(Self.mirrorHost).count == 1)
    }

    @Test("an offline download keeps its network error")
    func anOfflineDownloadKeepsItsNetworkError() async throws {
        let e = await Self.failureOf { _ = try await download(Self.gutenbergBook("9990000")) }

        let urlError = try #require(e as? URLError, "\(e)")
        #expect(urlError.code == .cannotFindHost)
        #expect(urlError.failingURL?.host() == Self.primaryHost)
    }

    // MARK: I-1: three kinds of failure (5xx / offline / timeout-reset-stream-TLS)

    /// Opens the breaker through a search; returns the request count after it (Kotlin clears them).
    private func openBreaker() async throws -> Int {
        transport.script(host: Self.primaryHost, .status(503))
        transport.script(host: Self.fallbackHost, try Self.resource("gutendex-search-dickens.json"))
        _ = try await client.search("dickens", page: 1)
        #expect(breaker.isOpen)
        return transport.requests.count
    }

    @Test("while the breaker is open a Gutendex timeout is the neutral error, not a network error")
    func whileOpenAGutendexTimeoutIsTheNeutralError() async throws {
        let mark = try await openBreaker()
        transport.script(host: Self.fallbackHost, .failure(URLError(.timedOut)))

        let e = await Self.failureOf { _ = try await client.search("dracula", page: 1) }

        #expect(e as? CatalogUnavailableError == CatalogUnavailableError(source: .gutenberg), "\(e)")
        #expect(breaker.isOpen, "still open")
        #expect(requests(since: mark).filter { $0.host() == Self.primaryHost } == [])
    }

    @Test("while the breaker is open a mirror download that times out is the neutral error")
    func whileOpenAMirrorTimeoutIsTheNeutralError() async throws {
        let mark = try await openBreaker()
        transport.script(host: Self.mirrorHost, .failure(URLError(.timedOut)))

        let e = await Self.failureOf { _ = try await download(Self.gutenbergBook("9990601")) }

        #expect(e as? CatalogUnavailableError == CatalogUnavailableError(source: .gutenberg), "\(e)")
        #expect(requests(since: mark).filter { $0.host() == Self.primaryHost } == [])
    }

    @Test("gutenberg_org hanging and Gutendex timing out opens the breaker")
    func primaryHangingAndGutendexTimingOutOpensTheBreaker() async throws {
        transport.script(host: Self.primaryHost, .failure(URLError(.timedOut)))
        transport.script(host: Self.fallbackHost, .failure(URLError(.timedOut)))

        let e = await Self.failureOf { _ = try await client.search("dickens", page: 1) }

        #expect(e as? CatalogUnavailableError == CatalogUnavailableError(source: .gutenberg), "\(e)")
        // The next search goes straight to Gutendex: no second 30 s wait on gutenberg.org.
        transport.script(host: Self.fallbackHost, try Self.resource("gutendex-search-dickens.json"))
        #expect(try await client.search("dickens", page: 1).books.first?.title == "A Tale of Two Cities")
        #expect(requestsTo(Self.primaryHost).count == 1, "gutenberg.org asked once")
    }

    @Test("gutenberg_org offline and Gutendex timing out is the neutral error")
    func primaryOfflineAndGutendexTimingOutIsTheNeutralError() async throws {
        transport.script(host: Self.fallbackHost, .failure(URLError(.timedOut))) // gutenberg.org: unknown host

        let e = await Self.failureOf { _ = try await client.search("dickens", page: 1) }

        #expect(e as? CatalogUnavailableError == CatalogUnavailableError(source: .gutenberg), "\(e)")
        #expect(breaker.isOpen, "Gutendex was reached: the device is online")
    }

    @Test("timeouts, resets, broken streams and TLS failures on gutenberg_org fall back")
    func timeoutsResetsStreamsAndTLSFallBack() async throws {
        transport.script(host: Self.fallbackHost, try Self.resource("gutendex-search-dickens.json"))
        // Kotlin's exceptions as URLSession reports them (the brief's mapping).
        let failures: [URLError.Code] = [
            .networkConnectionLost,  // IOException("unexpected end of stream …", EOFException)
            .networkConnectionLost,  // StreamResetException(REFUSED_STREAM)
            .secureConnectionFailed, // SSLHandshakeException
            .networkConnectionLost,  // SocketException("Connection reset")
            .timedOut,               // InterruptedIOException (OkHttp's call timeout)
            .timedOut,               // SocketTimeoutException
        ]
        for failure in failures {
            clock.advance(by: GutenbergBreaker.openFor * 2)
            let mark = transport.requests.count
            transport.script(host: Self.primaryHost, .failure(URLError(failure)))

            let page: Result<CatalogPage, any Error>
            do { page = .success(try await client.search("dickens", page: 1)) } catch { page = .failure(error) }

            #expect((try? page.get())?.books.first?.title == "A Tale of Two Cities", "\(failure) → \(page)")
            #expect(requests(since: mark).map { $0.host() } == [Self.primaryHost, Self.fallbackHost], "\(failure)")
            #expect(breaker.isOpen, "\(failure)")
        }
    }

    @Test("with no network every offline kind keeps the network error")
    func withNoNetworkEveryOfflineKindKeepsTheNetworkError() async throws {
        // UnknownHostException, ConnectException, NoRouteToHostException.
        for code in [URLError.Code.cannotFindHost, .cannotConnectToHost, .notConnectedToInternet] {
            transport.script(host: Self.primaryHost, .failure(Self.offline(Self.primaryHost, code)))
            transport.script(host: Self.fallbackHost, .failure(Self.offline(Self.fallbackHost)))

            let e = await Self.failureOf { _ = try await client.search("dickens", page: 1) }

            // The primary's own error.
            let urlError = try #require(e as? URLError, "\(code) → \(e)")
            #expect(urlError.code == code)
            #expect(urlError.failingURL?.host() == Self.primaryHost, "\(code)")
            #expect(!breaker.isOpen, "\(code)")
        }
    }

    // MARK: I-3: any other failure is not "unavailable"

    @Test("while the breaker is open a book missing on the mirror keeps its own error")
    func whileOpenABookMissingOnTheMirrorKeepsItsOwnError() async throws {
        _ = try await openBreaker()
        transport.script(host: Self.mirrorHost, .status(404))

        let e = await Self.failureOf { _ = try await download(Self.gutenbergBook("9990404")) }

        #expect(!(e is CatalogUnavailableError), "\(e)")
        #expect(e as? CatalogHTTPError == CatalogHTTPError(status: 404), "\(e)")
        #expect(CatalogMessages.text(for: e, .download) == "Download failed: HTTP 404")
    }

    @Test("a Gutendex answer that is not JSON keeps its own error")
    func aGutendexAnswerThatIsNotJSONKeepsItsOwnError() async throws {
        transport.script(host: Self.primaryHost, .status(503))
        transport.script(host: Self.fallbackHost, .body(Data("<html>Cloudflare</html>".utf8)))

        let e = await Self.failureOf { _ = try await client.search("dickens", page: 1) }

        #expect(!(e is CatalogUnavailableError), "\(e)")
        #expect(e is CatalogAnswerError, "\(e)")
        #expect(breaker.isOpen, "gutenberg.org answered 503: the breaker opens")
    }

    @Test("a bug in the fallback keeps its own error")
    func aBugInTheFallbackKeepsItsOwnError() async throws {
        struct Bug: Error, Equatable { let message: String }
        _ = try await openBreaker()
        transport.script(host: Self.mirrorHost, .failure(Bug(message: "bug")))

        let e = await Self.failureOf { _ = try await download(Self.gutenbergBook("9990500")) }

        #expect(e as? Bug == Bug(message: "bug"), "\(e)")
    }

    // MARK: M-1: cancellation

    // A call can fail with its own timeout after the caller is gone (Kotlin: a blocking execute()
    // is not interrupted). That is the cancellation, not an outage.
    @Test(
        "a download cancelled during the gutenberg_org call never reaches the mirror or opens the breaker",
        .timeLimit(.minutes(1))
    )
    func aDownloadCancelledDuringThePrimaryCall() async throws {
        transport.script(host: Self.primaryHost, .failWhenCancelled(URLError(.timedOut)))
        transport.script(host: Self.mirrorHost, Self.fileServer)

        var arrivals = transport.arrivals.makeAsyncIterator()
        let job = Task { [self] in try await download(Self.gutenbergBook("9990700")) }
        let arrived = await arrivals.next()
        #expect(arrived?.host() == Self.primaryHost)
        job.cancel()
        let result = await job.result

        #expect(throws: CancellationError.self) { try result.get() }
        #expect(requestsTo(Self.mirrorHost) == [])
        #expect(!breaker.isOpen, "a cancellation must not open the breaker")
    }

    // Not in Kotlin (the brief: a cancelled task never opens the breaker): a cancel during the
    // fallback's call, after gutenberg.org failed, ends as the cancellation.
    @Test("a download cancelled during the mirror call ends as a cancellation and opens no breaker",
          .timeLimit(.minutes(1)))
    func aDownloadCancelledDuringTheMirrorCall() async throws {
        transport.script(host: Self.primaryHost, .status(503))
        transport.script(host: Self.mirrorHost, .failWhenCancelled(URLError(.timedOut)))

        var arrivals = transport.arrivals.makeAsyncIterator()
        let job = Task { [self] in try await download(Self.gutenbergBook("9990701")) }
        let first = await arrivals.next()
        let second = await arrivals.next()
        #expect([first?.host(), second?.host()] == [Self.primaryHost, Self.mirrorHost])
        job.cancel()
        let result = await job.result

        #expect(throws: CancellationError.self) { try result.get() }
        #expect(!breaker.isOpen, "a cancellation must not open the breaker")
    }
}

/// The breaker's injected monotonic clock: moved by the test, never by time passing.
private final class TestClock: Sendable {
    private let start = ContinuousClock.now
    private let elapsed = Mutex(Duration.zero)

    func now() -> ContinuousClock.Instant { start + elapsed.withLock { $0 } }

    func advance(by duration: Duration) { elapsed.withLock { $0 += duration } }
}

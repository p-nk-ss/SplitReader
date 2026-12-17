import Foundation
import MirrolitCore
import Testing
@testable import MirrolitData

/// The three catalog source clients and the repository that routes between them, driven through
/// `ScriptedCatalogTransport` (no network). The first six tests are ported from
/// `data/catalog/CatalogUnavailableTest.kt` under their names.
@Suite struct CatalogClientsTests {

    // MARK: Fixtures

    /// A captured answer committed with the Core tests (gutenberg.org and Standard Ebooks, 2026-12-13).
    private static func captured(_ name: String) throws -> Data {
        try Data(contentsOf: repoRoot.appendingPathComponent(
            "ios/Packages/MirrolitCore/Tests/MirrolitCoreTests/Fixtures/catalog/\(name)"))
    }

    /// A real Gutendex answer, read where the Android tests keep it.
    private static func gutendex(_ name: String) throws -> Data {
        try Data(contentsOf: repoRoot.appendingPathComponent("app/src/test/resources/catalog/\(name)"))
    }

    private static let maintenancePage = Data("<html><body>Down for maintenance</body></html>".utf8)

    private static func book(_ source: CatalogSource, _ id: String) -> CatalogBook {
        CatalogBook(
            source: source, id: id, title: "T", author: "A", languages: [], coverUrl: nil,
            epubUrl: URL(string: "https://example.invalid/\(id).epub")!
        )
    }

    /// A transport that answers every URL the test will ask with `status`.
    private static func answering(_ status: Int, _ urls: URL...) -> ScriptedCatalogTransport {
        let transport = ScriptedCatalogTransport()
        for url in urls { transport.script(url, .status(status)) }
        return transport
    }

    private static func failure(_ body: () async throws -> Void) async -> (any Error)? {
        do { try await body() } catch { return error }
        return nil
    }

    private static let catalogDown = "This catalog is temporarily unavailable. Try again later."

    // MARK: Ported from CatalogUnavailableTest.kt

    @Test("a Gutenberg search answered 503 says the catalog is temporarily unavailable")
    func gutenbergSearch503() async throws {
        let client = GutenbergCatalogClient(transport: Self.answering(503, GutenbergFeed.searchURL("")))

        let error = try #require(await Self.failure { _ = try await client.search("", page: 1) })

        #expect(error as? CatalogUnavailableError == CatalogUnavailableError(source: .gutenberg))
        #expect(CatalogMessages.text(for: error, .search) == Self.catalogDown)
    }

    @Test("a Gutenberg query answered 500 says the catalog is temporarily unavailable")
    func gutenbergQuery500() async throws {
        let client = GutenbergCatalogClient(transport: Self.answering(500, GutenbergFeed.searchURL("dickens")))

        let error = try #require(await Self.failure { _ = try await client.search("dickens", page: 1) })

        #expect(CatalogMessages.text(for: error, .search) == Self.catalogDown)
    }

    @Test("a Gutenberg download answered 503 says the catalog is temporarily unavailable")
    func gutenbergDownload503() async throws {
        let book = Self.book(.gutenberg, "9999501")
        let client = GutenbergCatalogClient(transport: Self.answering(503, book.epubUrl))

        try await withTempDir { dir in
            let error = try #require(await Self.failure {
                try await client.downloadEpub(book, to: dir.appendingPathComponent("b.epub"))
            })
            #expect(CatalogMessages.text(for: error, .download) == Self.catalogDown)
        }
    }

    @Test("a Standard Ebooks search answered 503 says the catalog is temporarily unavailable")
    func standardEbooksSearch503() async throws {
        let client = StandardEbooksCatalogClient(transport: Self.answering(503, StandardEbooksListing.searchURL("")))

        let error = try #require(await Self.failure { _ = try await client.search("", page: 1) })

        #expect(error as? CatalogUnavailableError == CatalogUnavailableError(source: .standardEbooks))
        #expect(CatalogMessages.text(for: error, .search) == Self.catalogDown)
    }

    @Test("a Standard Ebooks download answered 502 says the catalog is temporarily unavailable")
    func standardEbooksDownload502() async throws {
        let book = Self.book(.standardEbooks, "a/b502")
        let client = StandardEbooksCatalogClient(transport: Self.answering(502, book.epubUrl))

        try await withTempDir { dir in
            let error = try #require(await Self.failure {
                try await client.downloadEpub(book, to: dir.appendingPathComponent("b.epub"))
            })
            #expect(error as? CatalogUnavailableError == CatalogUnavailableError(source: .standardEbooks))
            #expect(CatalogMessages.text(for: error, .download) == Self.catalogDown)
        }
    }

    @Test("a 404 is not reported as the source being unavailable")
    func a404IsNotUnavailable() async throws {
        let book = Self.book(.gutenberg, "9999404")
        let client = GutenbergCatalogClient(transport: Self.answering(404, GutenbergFeed.searchURL(""), book.epubUrl))

        let search = try #require(await Self.failure { _ = try await client.search("", page: 1) })
        #expect(!(search is CatalogUnavailableError), "\(search)")

        try await withTempDir { dir in
            let download = try #require(await Self.failure {
                try await client.downloadEpub(book, to: dir.appendingPathComponent("b.epub"))
            })
            #expect(CatalogMessages.text(for: download, .download) == "Download failed: HTTP 404")
        }
    }

    // MARK: Gutendex 5xx (the same rule, not in the Kotlin test)

    @Test func aGutendexSearchOrDownloadAnswered5xxIsUnavailable() async throws {
        let book = Self.book(.gutenberg, "77")
        let transport = ScriptedCatalogTransport()
        transport.script(GutendexAnswer.booksURL(search: "", page: 1), .status(503))
        transport.script(GutendexAnswer.mirrorEpubURL(id: "77"), .status(599))
        let client = GutendexCatalogClient(transport: transport)

        let search = try #require(await Self.failure { _ = try await client.search("", page: 1) })
        #expect(search as? CatalogUnavailableError == CatalogUnavailableError(source: .gutenberg))
        try await withTempDir { dir in
            let download = try #require(await Self.failure {
                try await client.downloadEpub(book, to: dir.appendingPathComponent("b.epub"))
            })
            #expect(download as? CatalogUnavailableError == CatalogUnavailableError(source: .gutenberg))
        }
    }

    @Test func statusesOutside500to599StayHTTPErrors() async throws {
        for status in [499, 600] {
            let client = StandardEbooksCatalogClient(transport: Self.answering(status, StandardEbooksListing.searchURL("")))
            let error = try #require(await Self.failure { _ = try await client.search("", page: 1) })
            #expect(error as? CatalogHTTPError == CatalogHTTPError(status: status))
        }
    }

    // MARK: Each client asks for Task 1's URL and returns the parsed answer

    @Test func gutenbergPopularAsksForThePopularFeedAndListsIt() async throws {
        let transport = ScriptedCatalogTransport()
        let body = try Self.captured("opds-popular.xml")
        transport.script(GutenbergFeed.searchURL(""), .body(body))

        let page = try await GutenbergCatalogClient(transport: transport).search("", page: 1)

        #expect(transport.requests == [GutenbergFeed.searchURL("")])
        let expected = try GutenbergFeed.books(fromFeed: String(decoding: body, as: UTF8.self))
        #expect(page == CatalogPage(books: expected, hasNext: false))
        #expect(page.books.count == 25)
    }

    @Test func gutenbergQueryAsksForTheSearchFeedAndIgnoresThePage() async throws {
        let transport = ScriptedCatalogTransport()
        let body = try Self.captured("opds-dickens.xml")
        transport.script(GutenbergFeed.searchURL("dickens"), .body(body))
        let client = GutenbergCatalogClient(transport: transport)

        let page = try await client.search("dickens", page: 3)

        #expect(transport.requests == [GutenbergFeed.searchURL("dickens")])
        let expected = try GutenbergFeed.books(fromFeed: String(decoding: body, as: UTF8.self))
        #expect(page == CatalogPage(books: expected, hasNext: false))
        #expect(page.books.first?.title == "A Christmas Carol in Prose; Being a Ghost Story of Christmas")
    }

    @Test func gutendexPopularAsksForPageOneAndKeepsItsNext() async throws {
        let transport = ScriptedCatalogTransport()
        let body = try Self.gutendex("gutendex-popular.json")
        transport.script(GutendexAnswer.booksURL(search: "", page: 1), .body(body))

        let page = try await GutendexCatalogClient(transport: transport).search("  ", page: 1)

        #expect(transport.requests == [GutendexAnswer.booksURL(search: "", page: 1)])
        #expect(page == (try GutendexAnswer.page(fromJSON: body)))
        #expect(page.hasNext)
        #expect(page.books.count == 31)
    }

    @Test func gutendexQueryAsksForTheTrimmedSearchAndTheGivenPage() async throws {
        let transport = ScriptedCatalogTransport()
        let body = try Self.gutendex("gutendex-search-dickens.json")
        let url = GutendexAnswer.booksURL(search: "dickens", page: 2)
        transport.script(url, .body(body))

        let page = try await GutendexCatalogClient(transport: transport).search(" dickens ", page: 2)

        #expect(transport.requests == [url])
        #expect(url.absoluteString == "https://gutendex.com/books/?search=dickens&page=2")
        #expect(page == (try GutendexAnswer.page(fromJSON: body)))
        #expect(page.books.first?.id == "98")
    }

    @Test func gutendexWithoutANextHasNoNextPage() async throws {
        let transport = ScriptedCatalogTransport()
        transport.script(GutendexAnswer.booksURL(search: "", page: 1),
                         .body(Data(#"{"count":0,"next":null,"results":[]}"#.utf8)))

        let page = try await GutendexCatalogClient(transport: transport).search("", page: 1)

        #expect(page == CatalogPage(books: [], hasNext: false))
    }

    @Test func standardEbooksDefaultAndQueryAskForTheListingAndIgnoreThePage() async throws {
        let transport = ScriptedCatalogTransport()
        let defaultBody = try Self.captured("se-default.html")
        let dickensBody = try Self.captured("se-dickens.html")
        transport.script(StandardEbooksListing.searchURL(""), .body(defaultBody))
        transport.script(StandardEbooksListing.searchURL("dickens"), .body(dickensBody))
        let client = StandardEbooksCatalogClient(transport: transport)

        let popular = try await client.search("", page: 2)
        let dickens = try await client.search("dickens", page: 5)

        #expect(transport.requests == [StandardEbooksListing.searchURL(""), StandardEbooksListing.searchURL("dickens")])
        let expectedPopular = try StandardEbooksListing.books(fromHTML: String(decoding: defaultBody, as: UTF8.self))
        let expectedDickens = try StandardEbooksListing.books(fromHTML: String(decoding: dickensBody, as: UTF8.self))
        #expect(!expectedPopular.isEmpty)
        #expect(popular == CatalogPage(books: expectedPopular, hasNext: false))
        #expect(dickens == CatalogPage(books: expectedDickens, hasNext: false))
        #expect(dickens.books.count == 12)
    }

    @Test func aStandardEbooksAnswerWithoutResultsMarkupIsAFailedSearch() async throws {
        let transport = ScriptedCatalogTransport()
        transport.script(StandardEbooksListing.searchURL("dickens"), .body(Self.maintenancePage))
        let client = StandardEbooksCatalogClient(transport: transport)

        let error = try #require(await Self.failure { _ = try await client.search("dickens", page: 1) })

        #expect(error as? CatalogAnswerError == CatalogAnswerError())
        #expect(CatalogMessages.text(for: error, .search) == "Search failed")
    }

    @Test func aStandardEbooksSearchWithNoResultsIsAnEmptyPage() async throws {
        let transport = ScriptedCatalogTransport()
        let html = """
            <html><body><main typeof="schema:SearchResultsPage">
            <p>No ebooks matched your filters.</p></main></body></html>
            """
        transport.script(StandardEbooksListing.searchURL("zzzz"), .body(Data(html.utf8)))

        let page = try await StandardEbooksCatalogClient(transport: transport).search("zzzz", page: 1)

        #expect(page == CatalogPage(books: [], hasNext: false))
    }

    // MARK: Other errors pass unchanged

    @Test func a404StaysAnHTTPErrorForEveryClient() async throws {
        let transport = ScriptedCatalogTransport()
        transport.script(GutenbergFeed.searchURL("x"), .status(404))
        transport.script(GutendexAnswer.booksURL(search: "x", page: 1), .status(404))
        transport.script(StandardEbooksListing.searchURL("x"), .status(404))
        transport.script(GutendexAnswer.mirrorEpubURL(id: "5"), .status(404))
        transport.script(Self.book(.gutenberg, "5").epubUrl, .status(404))
        transport.script(Self.book(.standardEbooks, "a/b").epubUrl, .status(404))

        for client in Self.clients(transport) {
            let search = try #require(await Self.failure { _ = try await client.search("x", page: 1) })
            #expect(search as? CatalogHTTPError == CatalogHTTPError(status: 404), "\(type(of: client))")
            let book = Self.book(client.source, client.source == .gutenberg ? "5" : "a/b")
            try await withTempDir { dir in
                let download = try #require(await Self.failure {
                    try await client.downloadEpub(book, to: dir.appendingPathComponent("b.epub"))
                })
                #expect(download as? CatalogHTTPError == CatalogHTTPError(status: 404), "\(type(of: client))")
            }
        }
    }

    @Test func aTimeoutPassesUnchanged() async throws {
        let transport = ScriptedCatalogTransport()
        let timeout = URLError(.timedOut)
        transport.script(GutenbergFeed.searchURL("x"), .failure(timeout))
        transport.script(GutendexAnswer.booksURL(search: "x", page: 1), .failure(timeout))
        transport.script(StandardEbooksListing.searchURL("x"), .failure(timeout))
        transport.script(GutendexAnswer.mirrorEpubURL(id: "5"), .failure(timeout))
        transport.script(Self.book(.gutenberg, "5").epubUrl, .failure(timeout))
        transport.script(Self.book(.standardEbooks, "a/b").epubUrl, .failure(timeout))

        for client in Self.clients(transport) {
            let search = try #require(await Self.failure { _ = try await client.search("x", page: 1) })
            #expect((search as? URLError)?.code == .timedOut, "\(type(of: client))")
            let book = Self.book(client.source, client.source == .gutenberg ? "5" : "a/b")
            try await withTempDir { dir in
                let download = try #require(await Self.failure {
                    try await client.downloadEpub(book, to: dir.appendingPathComponent("b.epub"))
                })
                #expect((download as? URLError)?.code == .timedOut, "\(type(of: client))")
            }
        }
    }

    @Test func anUnreadableAnswerIsAnAnswerError() async throws {
        // Not a feed / not JSON / not a listing, and bytes that are not UTF-8 at all.
        for body in [Data("not a feed".utf8), Data([0xFF, 0xFE, 0xC3, 0x28, 0x80])] {
            let transport = ScriptedCatalogTransport()
            transport.script(GutenbergFeed.searchURL("x"), .body(body))
            transport.script(GutendexAnswer.booksURL(search: "x", page: 1), .body(body))
            transport.script(StandardEbooksListing.searchURL("x"), .body(body))

            for client in Self.clients(transport) {
                let error = try #require(await Self.failure { _ = try await client.search("x", page: 1) })
                #expect(error as? CatalogAnswerError == CatalogAnswerError(), "\(type(of: client))")
            }
        }
    }

    @Test func aFeedWithBytesThatAreNotUTF8IsReadLeniently() async throws {
        let feed = Data(#"<?xml version="1.0"?><feed xmlns="http://www.w3.org/2005/Atom"><entry><id>https://www.gutenberg.org/ebooks/7.opds</id><title>A"#.utf8)
            + Data([0xFF]) + Data("B</title></entry></feed>".utf8)
        let transport = ScriptedCatalogTransport()
        transport.script(GutenbergFeed.searchURL(""), .body(feed))

        let page = try await GutenbergCatalogClient(transport: transport).search("", page: 1)

        #expect(page.books.map(\.title) == ["A\u{FFFD}B"])
    }

    // MARK: Downloads

    @Test func eachClientDownloadsItsFileIntoTheGivenFile() async throws {
        let transport = ScriptedCatalogTransport()
        let gutenberg = Self.book(.gutenberg, "1342").with(epubUrl: GutenbergFeed.epubURL(id: "1342"))
        // Gutendex always fetches the mirror, whatever address the book carries.
        let gutendex = Self.book(.gutenberg, "98").with(epubUrl: GutenbergFeed.epubURL(id: "98"))
        let standard = Self.book(.standardEbooks, "a/b")
        transport.script(gutenberg.epubUrl, .body(Data("gutenberg".utf8)))
        transport.script(GutendexAnswer.mirrorEpubURL(id: "98"), .body(Data("mirror".utf8)))
        transport.script(gutendex.epubUrl, .body(Data("not the mirror".utf8)))
        transport.script(standard.epubUrl, .body(Data("standard".utf8)))

        try await withTempDir { dir in
            let files = (1...3).map { dir.appendingPathComponent("\($0).epub") }
            try await GutenbergCatalogClient(transport: transport).downloadEpub(gutenberg, to: files[0])
            try await GutendexCatalogClient(transport: transport).downloadEpub(gutendex, to: files[1])
            try await StandardEbooksCatalogClient(transport: transport).downloadEpub(standard, to: files[2])

            #expect(transport.requests == [gutenberg.epubUrl, GutendexAnswer.mirrorEpubURL(id: "98"), standard.epubUrl])
            #expect(try Data(contentsOf: files[0]) == Data("gutenberg".utf8))
            #expect(try Data(contentsOf: files[1]) == Data("mirror".utf8))
            #expect(try Data(contentsOf: files[2]) == Data("standard".utf8))
        }
    }

    // MARK: Repository

    @Test func theRepositoryRoutesBySource() async throws {
        // Gutendex stands for the Gutenberg source here: its download fetches the mirror, not the
        // book's own address, so a download routed to the wrong client asks for another URL.
        let transport = ScriptedCatalogTransport()
        let gutenbergSearch = GutendexAnswer.booksURL(search: "q", page: 2)
        let standardSearch = StandardEbooksListing.searchURL("q")
        transport.script(gutenbergSearch, .body(try Self.gutendex("gutendex-search-dickens.json")))
        transport.script(standardSearch, .body(try Self.captured("se-dickens.html")))
        let gutenbergBook = Self.book(.gutenberg, "1")
        let standardBook = Self.book(.standardEbooks, "a/b")
        let mirror = GutendexAnswer.mirrorEpubURL(id: "1")
        transport.script(mirror, .body(Data("g".utf8)))
        transport.script(gutenbergBook.epubUrl, .body(Data("wrong".utf8)))
        transport.script(GutendexAnswer.mirrorEpubURL(id: standardBook.id), .body(Data("wrong".utf8)))
        transport.script(standardBook.epubUrl, .body(Data("s".utf8)))
        let repository = CatalogRepositoryImpl(clients: [
            StandardEbooksCatalogClient(transport: transport),
            GutendexCatalogClient(transport: transport),
        ])

        let gutenberg = try await repository.search("q", source: .gutenberg, page: 2)
        let standard = try await repository.search("q", source: .standardEbooks, page: 2)
        #expect(gutenberg.books.allSatisfy { $0.source == .gutenberg } && !gutenberg.books.isEmpty)
        #expect(standard.books.allSatisfy { $0.source == .standardEbooks } && !standard.books.isEmpty)

        try await withTempDir { dir in
            let g = dir.appendingPathComponent("g.epub")
            let s = dir.appendingPathComponent("s.epub")
            try await repository.downloadEpub(standardBook, to: s)
            try await repository.downloadEpub(gutenbergBook, to: g)
            #expect(try Data(contentsOf: g) == Data("g".utf8))
            #expect(try Data(contentsOf: s) == Data("s".utf8))
        }
        #expect(transport.requests == [gutenbergSearch, standardSearch, standardBook.epubUrl, mirror])
    }

    @Test func aSourceWithoutAClientIsAnErrorNotACrash() async throws {
        let repository = CatalogRepositoryImpl(clients: [GutenbergCatalogClient(transport: ScriptedCatalogTransport())])

        let error = try #require(await Self.failure { _ = try await repository.search("", source: .standardEbooks, page: 1) })

        #expect(error as? CatalogClientMissingError == CatalogClientMissingError(source: .standardEbooks))
    }

    // MARK: Hostile queries (Review Focus 3)

    @Test(arguments: [
        "a&b +c#d «é» 🙂",
        String(repeating: "ab+&#%é🙂", count: 625),
        #"say "don't" 100% 'x' %20 %zz"#,
        "שלום עולם مرحبا بالعالم",
    ])
    func aHostileQueryReachesTheTransportAsOneExactValue(_ query: String) async throws {
        let transport = ScriptedCatalogTransport()
        transport.script(GutenbergFeed.searchURL(query), .body(try Self.captured("opds-dickens.xml")))
        transport.script(GutendexAnswer.booksURL(search: query, page: 1), .body(Data(#"{"next":null,"results":[]}"#.utf8)))
        transport.script(StandardEbooksListing.searchURL(query), .body(try Self.captured("se-dickens.html")))

        for client in Self.clients(transport) {
            _ = try await client.search(query, page: 1)
        }

        #expect(transport.requests.count == 3)
        for (url, name) in zip(transport.requests, ["query", "search", "query"]) {
            let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            #expect(items.filter { $0.name == name }.map(\.value) == [query], "\(url.host() ?? "")")
            #expect(url.fragment == nil)
            // A raw "+" would reach the server as a space.
            #expect(!(url.query(percentEncoded: true) ?? "").contains("+"), "\(url.host() ?? "")")
        }
    }

    // MARK: Cancellation

    @Test func aHangingAnswerEndsWhenTheSearchIsCancelled() async throws {
        let transport = ScriptedCatalogTransport()
        transport.script(GutenbergFeed.searchURL(""), .hang)
        let client = GutenbergCatalogClient(transport: transport)

        var arrivals = transport.arrivals.makeAsyncIterator()
        let search = Task { try await client.search("", page: 1) }
        let arrived = await arrivals.next()
        #expect(arrived == GutenbergFeed.searchURL(""))
        #expect(transport.requests == [GutenbergFeed.searchURL("")])
        search.cancel()

        let result = await search.result
        #expect(throws: CancellationError.self) { try result.get() }
    }

    // MARK: Helpers

    private static func clients(_ transport: ScriptedCatalogTransport) -> [any CatalogSourceClient] {
        [
            GutenbergCatalogClient(transport: transport),
            GutendexCatalogClient(transport: transport),
            StandardEbooksCatalogClient(transport: transport),
        ]
    }
}

import Foundation
import Testing
@testable import MirrolitCore

/// The catalog's three parsers and their URLs: gutenberg.org's OPDS feed (`GutenbergFeed`), the
/// Gutendex JSON (`GutendexAnswer`) and Standard Ebooks' listing (`StandardEbooksListing`). The
/// Gutendex tests are ported from `data/catalog/GutenbergFailoverTest.kt` under their names.
@Suite struct CatalogParsingTests {

    // MARK: Fixtures

    /// A captured answer in `Fixtures/catalog` (gutenberg.org and Standard Ebooks, 2026-12-13).
    private static func captured(_ name: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/catalog", isDirectory: true).appendingPathComponent(name)
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// A real Gutendex answer, read where the Android tests keep it.
    private static func gutendex(_ name: String) throws -> Data {
        try Data(contentsOf: repoRoot.appendingPathComponent("app/src/test/resources/catalog/\(name)"))
    }

    private static func feed(entries: String) -> String {
        """
        <?xml version="1.0" encoding="utf-8"?>
        <feed xmlns="http://www.w3.org/2005/Atom">\(entries)</feed>
        """
    }

    private static func entry(id: String, title: String, author: String = "Someone") -> String {
        "<entry><id>\(id)</id><title>\(title)</title><content type=\"text\">\(author)</content></entry>"
    }

    // MARK: gutenberg.org OPDS

    @Test func popularFeedListsItsTwentyFiveBooks() throws {
        let books = try GutenbergFeed.books(fromFeed: Self.captured("opds-popular.xml"))

        #expect(books.count == 25)
        let first = try #require(books.first)
        #expect(first == CatalogBook(
            source: .gutenberg,
            id: "1342",
            title: "Pride and Prejudice",
            author: "Jane Austen",
            languages: [],
            coverUrl: URL(string: "https://www.gutenberg.org/cache/epub/1342/pg1342.cover.medium.jpg"),
            epubUrl: URL(string: "https://www.gutenberg.org/ebooks/1342.epub.images")!
        ))
        #expect(books.allSatisfy { $0.source == .gutenberg })
        #expect(books.allSatisfy { !$0.title.isEmpty })
    }

    @Test func searchFeedSkipsItsNavigationEntries() throws {
        let books = try GutenbergFeed.books(fromFeed: Self.captured("opds-dickens.xml"))

        #expect(books.count == 25)
        #expect(!books.contains { $0.title == "Authors" || $0.title == "Subjects" })
        #expect(books.first?.title == "A Christmas Carol in Prose; Being a Ghost Story of Christmas")
    }

    @Test func anEmptyFeedIsAnEmptyList() throws {
        #expect(try GutenbergFeed.books(fromFeed: "<feed/>") == [])
    }

    @Test func aFeedOfNavigationEntriesOnlyIsAnEmptyList() throws {
        let xml = Self.feed(entries:
            Self.entry(id: "https://www.gutenberg.org/ebooks/authors/search.opds/?query=x", title: "Authors")
                + Self.entry(id: "https://www.gutenberg.org/ebooks/subjects/search.opds/?query=x", title: "Subjects"))

        #expect(try GutenbergFeed.books(fromFeed: xml) == [])
    }

    @Test func anEntryTitledWithSpacesIsSkippedAndItsNeighboursKept() throws {
        let xml = Self.feed(entries:
            Self.entry(id: "https://www.gutenberg.org/ebooks/1.opds", title: "One")
                + Self.entry(id: "https://www.gutenberg.org/ebooks/2.opds", title: "   ")
                + Self.entry(id: "https://www.gutenberg.org/ebooks/3.opds", title: "Three"))

        #expect(try GutenbergFeed.books(fromFeed: xml).map(\.id) == ["1", "3"])
    }

    @Test func aTitleWithAnEntityAndAnInnerTagReadsAsItsText() throws {
        let xml = Self.feed(entries:
            Self.entry(id: "https://www.gutenberg.org/ebooks/7.opds", title: "War &amp; <i>Peace</i>"))

        #expect(try GutenbergFeed.books(fromFeed: xml).map(\.title) == ["War & Peace"])
    }

    @Test func anEntryWithoutAnAuthorIsByUnknownAuthor() throws {
        let xml = Self.feed(entries:
            "<entry><id>https://www.gutenberg.org/ebooks/9.opds</id><title>Nine</title></entry>")

        #expect(try GutenbergFeed.books(fromFeed: xml).map(\.author) == ["Unknown author"])
    }

    @Test func aTwoMegabyteFeedOnOneLineListsItsEntries() throws {
        let count = 8_000
        let entries = (1...count).map { i in
            Self.entry(id: "https://www.gutenberg.org/ebooks/\(i).opds",
                       title: "Book number \(i) of a very long single-line feed",
                       author: "Author \(i) of a very long single-line feed, padded out")
                + "<link rel=\"alternate\" href=\"https://www.gutenberg.org/ebooks/\(i)\"/>"
        }.joined()
        let xml = #"<?xml version="1.0" encoding="utf-8"?><feed xmlns="http://www.w3.org/2005/Atom">"#
            + entries + "</feed>"
        #expect(xml.utf8.count >= 2 * 1024 * 1024)
        #expect(!xml.contains("\n"))

        let books = try GutenbergFeed.books(fromFeed: xml)

        #expect(books.count == count)
        #expect(books.first?.id == "1")
        #expect(books.last?.id == "\(count)")
        #expect(books.last?.title == "Book number \(count) of a very long single-line feed")
    }

    @Test func anAuthorOf300CharactersIsKeptWhole() throws {
        let author = String(repeating: "Abcdefghij ", count: 27) + "Abc"
        #expect(author.count == 300)
        let xml = Self.feed(entries: Self.entry(id: "https://www.gutenberg.org/ebooks/5.opds", title: "Five", author: author))

        #expect(try GutenbergFeed.books(fromFeed: xml).map(\.author) == [author])
    }

    @Test func anEntryWithoutATitleElementIsSkippedAndItsNeighboursListed() throws {
        let xml = Self.feed(entries:
            Self.entry(id: "https://www.gutenberg.org/ebooks/1.opds", title: "One")
                + "<entry><id>https://www.gutenberg.org/ebooks/2.opds</id><content type=\"text\">Someone</content></entry>"
                + Self.entry(id: "https://www.gutenberg.org/ebooks/3.opds", title: "Three"))

        #expect(try GutenbergFeed.books(fromFeed: xml).map(\.id) == ["1", "3"])
    }

    @Test func textThatIsNotAFeedCannotBeRead() {
        #expect(throws: CatalogAnswerError()) { try GutenbergFeed.books(fromFeed: "not a feed") }
    }

    @Test func aBlankQueryAsksForThePopularList() {
        #expect(GutenbergFeed.searchURL("  ").absoluteString
            == "https://www.gutenberg.org/ebooks/search.opds/?sort_order=downloads")
        #expect(GutenbergFeed.searchURL("dickens").absoluteString
            == "https://www.gutenberg.org/ebooks/search.opds/?query=dickens")
    }

    @Test func aHostileQueryArrivesAsOneExactValue() throws {
        let url = GutenbergFeed.searchURL("a&b +c#d")

        #expect(url.absoluteString.contains("%2B"))
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(items == [URLQueryItem(name: "query", value: "a&b +c#d")])
    }

    @Test func gutenbergBookFilesAreBuiltFromTheId() {
        #expect(GutenbergFeed.epubURL(id: "84").absoluteString == "https://www.gutenberg.org/ebooks/84.epub.images")
    }

    // MARK: Gutendex (ported from GutenbergFailoverTest.kt)

    @Test("Gutendex results skip audio books, copyrighted books and books without an EPUB")
    func gutendexSkipsAudioAndCopyrighted() throws {
        let ids = try GutendexAnswer.page(fromJSON: Self.gutendex("gutendex-search-dickens.json")).books.map(\.id)

        // 32 results, 11 of them LibriVox audio (media_type "Sound", copyright true, no EPUB).
        #expect(ids.count == 21)
        #expect(!ids.contains("9695"), "9695 is an audio book")
        #expect(Array(ids.prefix(3)) == ["98", "1400", "46"])
    }

    @Test("a copyrighted text and a text without an EPUB are skipped")
    func gutendexSkipsCopyrightedAndEpubless() throws {
        let ids = try GutendexAnswer.page(fromJSON: Self.gutendex("gutendex-popular.json")).books.map(\.id)

        #expect(!ids.contains("5200"), "5200 Metamorphosis is marked copyright")
        #expect(ids.count == 31)

        let json = """
            {"count":2,"next":null,"previous":null,"results":[
              {"id":1,"title":"No epub","authors":[],"languages":["en"],"copyright":false,"media_type":"Text",
               "formats":{"text/html":"https://www.gutenberg.org/ebooks/1.html.images"}},
              {"id":2,"title":"Has epub","authors":[],"languages":["en"],"copyright":false,"media_type":"Text",
               "formats":{"application/epub+zip":"https://www.gutenberg.org/ebooks/2.epub3.images"}}]}
            """
        #expect(try GutendexAnswer.page(fromJSON: Data(json.utf8)).books.map(\.id) == ["2"])
    }

    @Test("Gutendex books are mapped like the OPDS feed, with mirror cover and EPUB urls")
    func gutendexMapsLikeTheFeed() throws {
        let page = try GutendexAnswer.page(fromJSON: Self.gutendex("gutendex-search-dickens.json"))
        let book = try #require(page.books.first)

        #expect(book == CatalogBook(
            source: .gutenberg,
            id: "98",
            title: "A Tale of Two Cities",
            author: "Charles Dickens",
            languages: [], // as gutenberg.org's OPDS rows: no language chip (M-4)
            coverUrl: URL(string: "https://gutenberg.pglaf.org/cache/epub/98/pg98.cover.medium.jpg"),
            epubUrl: URL(string: "https://gutenberg.pglaf.org/cache/epub/98/pg98-images.epub")!
        ))
        #expect(page.hasNext, "next page exists")
        #expect(page.books.filter { $0.id == "28198" }.map(\.author) == ["Unknown author"])
        #expect(page.books.filter { $0.id == "25851" }.map(\.author) == ["John Forster"])
    }

    // gutenberg.org's OPDS rows (autocat3 BaseSearcher.format_author) are libgutenberg's
    // DublinCore.make_pretty_name per author (split on ", ", reverse, join with spaces, drop
    // "(…)", squeeze spaces) joined by DublinCore.strunk ("A and B", "A, B, and C"). Same here.
    @Test("author names read as gutenberg_org's OPDS feed shows them")
    func gutendexAuthorNames() throws {
        let books = try GutendexAnswer.page(fromJSON: Self.gutendex("gutendex-popular.json")).books
        let authors = Dictionary(books.map { ($0.id, $0.author) }, uniquingKeysWith: { _, last in last })

        #expect(authors["1342"] == "Jane Austen")
        #expect(authors["84"] == "Mary Wollstonecraft Shelley")
        #expect(authors["1661"] == "Arthur Conan Doyle")
        #expect(authors["64317"] == "F. Scott Fitzgerald")
        #expect(authors["2600"] == "graf Leo Tolstoy")
        #expect(authors["1184"] == "Alexandre Dumas and Auguste Maquet")
        #expect(authors["1727"] == "Homer")
    }

    @Test("names with a suffix and three authors read as gutenberg_org shows them")
    func gutendexSuffixesAndThreeAuthors() {
        #expect(GutendexAnswer.displayName("King, Martin Luther, Jr.") == "Jr. Martin Luther King")
        #expect(GutendexAnswer.displayName("Marcus Aurelius, Emperor of Rome") == "Emperor of Rome Marcus Aurelius")
        #expect(GutendexAnswer.displayName("Forster, E. M. (Edward Morgan)") == "E. M. Forster")
        #expect(GutendexAnswer.authorLine(["Austen, Jane"]) == "Jane Austen")
        #expect(
            GutendexAnswer.authorLine(["Twain, Mark", "Warner, Charles Dudley", "Austen, Jane"])
                == "Mark Twain, Charles Dudley Warner, and Jane Austen"
        )
        #expect(GutendexAnswer.authorLine([]) == "Unknown author")
    }

    @Test func gutendexNullResultsIsAnEmptyPageThatKeepsItsNext() throws {
        let withNext = #"{"count":0,"next":"https://gutendex.com/books/?page=2","results":null}"#
        let withoutNext = #"{"count":0,"next":null,"results":null}"#

        #expect(try GutendexAnswer.page(fromJSON: Data(withNext.utf8)) == CatalogPage(books: [], hasNext: true))
        #expect(try GutendexAnswer.page(fromJSON: Data(withoutNext.utf8)) == CatalogPage(books: [], hasNext: false))
    }

    @Test func aMalformedGutendexBookIsSkippedAndItsNeighboursListed() throws {
        let json = """
            {"count":3,"next":null,"results":[
              {"id":10,"title":"Good","authors":[],"copyright":false,"media_type":"Text",
               "formats":{"application/epub+zip":"https://example.org/10.epub","text/html":null}},
              {"id":"eleven","title":5,"authors":[],"copyright":false,"media_type":"Text",
               "formats":{"application/epub+zip":"https://example.org/11.epub"}},
              {"id":12,"title":"Also good","authors":[{"name":"Austen, Jane"}],"copyright":false,"media_type":"Text",
               "formats":{"application/epub+zip":"https://example.org/12.epub"}}]}
            """

        #expect(try GutendexAnswer.page(fromJSON: Data(json.utf8)).books.map(\.id) == ["10", "12"])
    }

    @Test func aGutendexNextThatIsNotAStringStillMeansANextPage() throws {
        let json = #"{"count":0,"next":2,"results":[]}"#

        #expect(try GutendexAnswer.page(fromJSON: Data(json.utf8)).hasNext)
    }

    @Test func gutendexJSONThatIsNotAnObjectCannotBeRead() {
        #expect(throws: CatalogAnswerError()) { try GutendexAnswer.page(fromJSON: Data("[1,2]".utf8)) }
        #expect(throws: CatalogAnswerError()) { try GutendexAnswer.page(fromJSON: Data("not a feed".utf8)) }
    }

    @Test func gutendexURLs() {
        #expect(GutendexAnswer.booksURL(search: " dickens ", page: 2).absoluteString.hasSuffix("?search=dickens&page=2"))
        #expect(GutendexAnswer.booksURL(search: "", page: 1).absoluteString == "https://gutendex.com/books/?page=1")
        #expect(GutendexAnswer.mirrorEpubURL(id: "98").absoluteString
            == "https://gutenberg.pglaf.org/cache/epub/98/pg98-images.epub")
        #expect(GutendexAnswer.mirrorCoverURL(id: "98").absoluteString
            == "https://gutenberg.pglaf.org/cache/epub/98/pg98.cover.medium.jpg")
    }

    // MARK: Standard Ebooks

    @Test func standardEbooksListingReadsItsTwelveBooks() throws {
        let books = try StandardEbooksListing.books(fromHTML: Self.captured("se-dickens.html"))

        #expect(books.count == 12)
        let first = try #require(books.first)
        #expect(first.source == .standardEbooks)
        #expect(first.id == "charles-dickens/the-mystery-of-edwin-drood")
        #expect(first.title == "The Mystery of Edwin Drood")
        #expect(first.author == "Charles Dickens")
        #expect(first.languages == ["en"])
        #expect(first.pageUrl?.absoluteString == "https://standardebooks.org/ebooks/charles-dickens/the-mystery-of-edwin-drood")
        #expect(books.allSatisfy { $0.epubUrl == nil && $0.pageUrl != nil }, "the app asks for no file of this source")
        let cover = try #require(first.coverUrl?.absoluteString)
        #expect(cover.hasPrefix("https://standardebooks.org/images/covers/"))
        #expect(cover.hasSuffix("/cover@2x.jpg"))
    }

    @Test func aListingItemWithoutAboutUsesItsTitleLinkAndTheDefaultCover() throws {
        let html = """
            <html><body><ol><li typeof="schema:Book">
            <p><a href="/ebooks/jane-austen/emma" property="schema:url"><span property="schema:name">Emma</span></a></p>
            </li></ol></body></html>
            """
        let books = try StandardEbooksListing.books(fromHTML: html)

        #expect(books.map(\.id) == ["jane-austen/emma"])
        #expect(books.map(\.author) == ["Unknown author"])
        #expect(books.first?.coverUrl?.absoluteString == "https://standardebooks.org/ebooks/jane-austen/emma/downloads/cover.jpg")
    }

    @Test func textThatIsNotAListingCannotBeRead() {
        #expect(throws: CatalogAnswerError()) { try StandardEbooksListing.books(fromHTML: "not a feed") }
    }

    @Test func standardEbooksDefaultListingReadsItsTwelveBooks() throws {
        let books = try StandardEbooksListing.books(fromHTML: Self.captured("se-default.html"))

        #expect(books.count == 12)
        #expect(books.first?.id == "sutton-e-griggs/overshadowed")
        // A slug with a translator has three segments.
        #expect(books.first { $0.id.hasPrefix("italo-svevo/") }?.pageUrl?.absoluteString
            == "https://standardebooks.org/ebooks/italo-svevo/confessions-of-zeno/beryl-de-zoete")
    }

    /// The slug comes from a web page: nothing but a path under `/ebooks/` may result.
    static let hostileSlugs = [
        "", "/", "emma", "jane-austen/", "/emma", "jane-austen//emma", "..", "../emma", "jane-austen/..",
        "jane-austen/../../donate", "./emma", "jane-austen/emma?x=1", "jane-austen/emma#x", "jane-austen/%2e%2e",
        "jane-austen/em ma", "jane-austen/emma\n", "jane-austen\\emma", "https://example.com/emma", "//example.com/emma",
        "javascript:alert(1)/x", "a@example.com/emma", "jane-austen/\u{E9}mma", "jane-austen/emma/downloads/emma.epub",
    ]

    @Test(arguments: hostileSlugs)
    func aSlugThatIsNoPlainPathHasNoPage(_ slug: String) {
        #expect(StandardEbooksListing.pageURL(slug: slug) == nil)
    }

    @Test func aListingItemWithAHostileSlugIsSkipped() throws {
        let html = """
            <html><body><ol>
            <li typeof="schema:Book" about="https://example.com/jane-austen/emma"><p><span property="schema:name">Elsewhere</span></p></li>
            <li typeof="schema:Book" about="/ebooks/../donate/now"><p><span property="schema:name">Up</span></p></li>
            <li typeof="schema:Book" about="https://standardebooks.org/ebooks/jane-austen/emma"><p><span property="schema:name">Emma</span></p></li>
            </ol></body></html>
            """

        let books = try StandardEbooksListing.books(fromHTML: html)

        #expect(books.map(\.id) == ["jane-austen/emma"])
        #expect(books.first?.pageUrl?.absoluteString == "https://standardebooks.org/ebooks/jane-austen/emma")
    }

    /// A Wi-Fi portal's login page or a redesigned site: an HTML page with neither books nor the
    /// listing's results markup is an answer that cannot be read ("Search failed"), not "No books found".
    @Test func anHTMLPageWithoutBooksOrResultsMarkupCannotBeRead() {
        let portal = """
            <!DOCTYPE html><html><head><title>Hotel Wi-Fi</title></head>
            <body><form action="/login"><input name="room"><button>Connect</button></form></body></html>
            """

        #expect(throws: CatalogAnswerError()) { try StandardEbooksListing.books(fromHTML: portal) }
    }

    /// A real search with no results: the normal listing page, with its results markup.
    @Test func aResultsPageWithNoBooksIsAnEmptyList() throws {
        let html = """
            <!DOCTYPE html><html><head><title>Ebooks - Standard Ebooks</title></head><body>
            <main class="ebooks" typeof="schema:SearchResultsPage" about="https://standardebooks.org/ebooks?query=zzzz">
            <p class="no-results">No ebooks matched your filters.</p></main></body></html>
            """

        #expect(try StandardEbooksListing.books(fromHTML: html) == [])
    }

    /// `typeof` is a list of types: a book item or a results page that carries more than one type
    /// is still one; a longer type that only starts with the name is not.
    @Test func typeofIsMatchedByWholeToken() throws {
        let listing = """
            <html><body><ol>
            <li typeof="schema:Book schema:CreativeWork" about="/ebooks/jane-austen/emma">
            <p><span property="schema:name">Emma</span></p></li>
            <li typeof="schema:BookSeries" about="/ebooks/jane-austen/series">
            <p><span property="schema:name">Series</span></p></li>
            <li typeof="SCHEMA:BOOK" about="/ebooks/jane-austen/persuasion">
            <p><span property="schema:name">Persuasion</span></p></li>
            </ol></body></html>
            """
        #expect(try StandardEbooksListing.books(fromHTML: listing).map(\.id) == ["jane-austen/emma", "jane-austen/persuasion"])

        let noResults = """
            <html><body><main typeof="schema:WebPage schema:SearchResultsPage">
            <p class="no-results">No ebooks matched your filters.</p></main></body></html>
            """
        #expect(try StandardEbooksListing.books(fromHTML: noResults) == [])
    }

    @Test func standardEbooksSearchURL() throws {
        #expect(StandardEbooksListing.searchURL(" ").absoluteString == "https://standardebooks.org/ebooks")
        let url = StandardEbooksListing.searchURL("a+b")
        #expect(url.absoluteString == "https://standardebooks.org/ebooks?query=a%2Bb")
    }

    // MARK: Model

    @Test func aBookIsKeyedBySourceAndIdAndCanMoveItsFile() throws {
        let book = try #require(try GutenbergFeed.books(fromFeed: Self.captured("opds-popular.xml")).first)
        let mirror = GutendexAnswer.mirrorEpubURL(id: book.id)

        #expect(book.listKey == "GUTENBERG/1342")
        #expect(book.with(epubUrl: mirror).epubUrl == mirror)
        #expect(book.with(epubUrl: mirror).title == book.title)
        #expect(CatalogSource.gutenberg.displayName == "Classics")
        #expect(CatalogSource.standardEbooks.displayName == "Standard Ebooks")
        #expect(CatalogSource.allCases.filter(\.opensInBrowser) == [.standardEbooks])
    }
}

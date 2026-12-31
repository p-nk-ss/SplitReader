import Foundation

/// A free public-domain book catalog the reader can browse (Kotlin `CatalogSource`). The raw values
/// are Kotlin's names.
public enum CatalogSource: String, CaseIterable, Sendable {
    // Display label only; the backing feed is Project Gutenberg, whose name is kept out of the UI.
    case gutenberg = "GUTENBERG"
    case standardEbooks = "STANDARD_EBOOKS"

    public var displayName: String {
        switch self {
        case .gutenberg: "Classics"
        case .standardEbooks: "Standard Ebooks"
        }
    }

    /// The reader gets this source's books in the browser: the app asks it for listings and covers,
    /// never for a book file (Standard Ebooks answers a download with a human check).
    public var opensInBrowser: Bool { self == .standardEbooks }
}

/// A book listed by a catalog (Kotlin `CatalogBook`). Only books with a DRM-free EPUB are listed. It has
/// either a file the app downloads (`epubUrl`) or a page the reader opens in the browser (`pageUrl`).
///
/// `id` is local to `source`: a numeric ebook id for Gutenberg ("1661"), an author/title slug for
/// Standard Ebooks ("charles-dickens/a-christmas-carol"); `listKey` combines the two.
public struct CatalogBook: Hashable, Sendable {
    public let source: CatalogSource
    public let id: String
    public let title: String
    public let author: String
    public let languages: [String]
    public let coverUrl: URL?
    /// The EPUB the app downloads; nil for a book the reader gets in the browser.
    public let epubUrl: URL?
    /// The book's own page, opened in the browser; nil for a book the app downloads.
    public let pageUrl: URL?

    /// A book the app downloads.
    public init(
        source: CatalogSource, id: String, title: String, author: String,
        languages: [String], coverUrl: URL?, epubUrl: URL
    ) {
        self.init(
            source: source, id: id, title: title, author: author, languages: languages, coverUrl: coverUrl,
            epubUrl: epubUrl, pageUrl: nil)
    }

    /// A book the reader gets in the browser, from its own page.
    public init(
        source: CatalogSource, id: String, title: String, author: String,
        languages: [String], coverUrl: URL?, pageUrl: URL
    ) {
        self.init(
            source: source, id: id, title: title, author: author, languages: languages, coverUrl: coverUrl,
            epubUrl: nil, pageUrl: pageUrl)
    }

    private init(
        source: CatalogSource, id: String, title: String, author: String,
        languages: [String], coverUrl: URL?, epubUrl: URL?, pageUrl: URL?
    ) {
        self.source = source
        self.id = id
        self.title = title
        self.author = author
        self.languages = languages
        self.coverUrl = coverUrl
        self.epubUrl = epubUrl
        self.pageUrl = pageUrl
    }

    /// Unique across sources: "GUTENBERG/1342".
    public var listKey: String { "\(source.rawValue)/\(id)" }

    /// The same book fetched from another address (Kotlin `copy(epubUrl = …)`).
    public func with(epubUrl: URL) -> CatalogBook {
        CatalogBook(
            source: source, id: id, title: title, author: author,
            languages: languages, coverUrl: coverUrl, epubUrl: epubUrl
        )
    }
}

/// One page of catalog results, and whether further pages exist.
public struct CatalogPage: Equatable, Sendable {
    public let books: [CatalogBook]
    public let hasNext: Bool

    public init(books: [CatalogBook], hasNext: Bool) {
        self.books = books
        self.hasNext = hasNext
    }
}

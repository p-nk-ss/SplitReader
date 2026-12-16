import Foundation

/// A free public-domain book catalog the reader can browse (Kotlin `CatalogSource`). The raw values
/// are Kotlin's names.
public enum CatalogSource: String, CaseIterable, Sendable {
    // Display label only; the backing feed is Project Gutenberg, whose name is kept out of the UI.
    case gutenberg = "GUTENBERG"
    case standardEbooks = "STANDARD_EBOOKS"

    public var displayName: String {
        switch self {
        case .gutenberg: "Open Library"
        case .standardEbooks: "Standard Ebooks"
        }
    }
}

/// A book listed by a catalog (Kotlin `CatalogBook`). Only books with a DRM-free EPUB are listed.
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
    public let epubUrl: URL

    public init(
        source: CatalogSource, id: String, title: String, author: String,
        languages: [String], coverUrl: URL?, epubUrl: URL
    ) {
        self.source = source
        self.id = id
        self.title = title
        self.author = author
        self.languages = languages
        self.coverUrl = coverUrl
        self.epubUrl = epubUrl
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

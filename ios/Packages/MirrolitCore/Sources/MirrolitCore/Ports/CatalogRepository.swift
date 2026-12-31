import Foundation

/// Search for one catalog `source` (Kotlin `CatalogSourceClient`). Implementations
/// own the source's networking and parsing; the repository routes to them by source.
public protocol CatalogSourceClient: Sendable {
    var source: CatalogSource { get }

    /// Searches the source; a blank `query` is the default listing (popular / newest). `page` is 1-based.
    func search(_ query: String, page: Int) async throws -> CatalogPage
}

/// A source whose books the app downloads (Kotlin `CatalogDownloadClient`). A source the reader gets
/// books from in the browser (`CatalogSource.opensInBrowser`) has no such client, so no path in the app
/// can ask it for a file.
public protocol CatalogDownloadClient: CatalogSourceClient {
    /// Writes `book`'s EPUB to `file`; the caller owns the file.
    func downloadEpub(_ book: CatalogBook, to file: URL) async throws
}

/// The catalog as the app sees it: every source behind one door.
public protocol CatalogRepository: Sendable {
    func search(_ query: String, source: CatalogSource, page: Int) async throws -> CatalogPage
    func downloadEpub(_ book: CatalogBook, to file: URL) async throws
}

/// Which library book a catalog book became ("GUTENBERG/1342" → its content key), so "Read" on a
/// book already in the library opens it without the network.
public protocol CatalogDownloads: Sendable {
    func libraryKey(of book: CatalogBook) -> String?
    func remember(_ libraryKey: String, for book: CatalogBook)
}

/// A source answered with a server error (HTTP 5xx), e.g. a maintenance page (Kotlin
/// `CatalogUnavailableException`). The reader's text names no source; `source` is for diagnostics.
public struct CatalogUnavailableError: Error, Equatable, Sendable {
    public let source: CatalogSource
    public init(source: CatalogSource) { self.source = source }
}

/// Any other unsuccessful HTTP status.
public struct CatalogHTTPError: Error, Equatable, Sendable {
    public let status: Int
    public init(status: Int) { self.status = status }
}

/// An answer that arrived but cannot be read as the feed, JSON or listing it should be.
public struct CatalogAnswerError: Error, Equatable, Sendable {
    public init() {}
}

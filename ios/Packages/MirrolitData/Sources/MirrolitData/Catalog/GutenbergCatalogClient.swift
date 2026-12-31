import Foundation
import MirrolitCore

/// gutenberg.org's OPDS feed (Kotlin `GutenbergCatalogClient`): the popular list for a blank query,
/// otherwise the search feed. One page only (`hasNext` is false, `page` is ignored); the EPUB is
/// fetched from the book's own address.
public struct GutenbergCatalogClient: CatalogDownloadClient {
    public let source: CatalogSource = .gutenberg
    private let transport: any CatalogTransport

    public init(transport: any CatalogTransport) {
        self.transport = transport
    }

    public func search(_ query: String, page: Int) async throws -> CatalogPage {
        // 503 + a maintenance page while Gutenberg is down: say so, not "HTTP 503".
        let body = try await catalogCall(source) { try await transport.get(GutenbergFeed.searchURL(query)) }
        return CatalogPage(books: try GutenbergFeed.books(fromFeed: catalogText(body)), hasNext: false)
    }

    public func downloadEpub(_ book: CatalogBook, to file: URL) async throws {
        guard let epub = book.epubUrl else { throw CatalogNoFileError(source: book.source) }
        try await catalogCall(source) { try await transport.download(epub, to: file) }
    }
}

/// Runs one transport call of `source`: a 5xx answer becomes `CatalogUnavailableError(source:)`
/// (Kotlin `throwIfUnavailable`); any other error passes unchanged.
func catalogCall<T>(_ source: CatalogSource, _ body: () async throws -> T) async throws -> T {
    do {
        return try await body()
    } catch let error as CatalogHTTPError where (500...599).contains(error.status) {
        throw CatalogUnavailableError(source: source)
    }
}

/// A feed's or listing's text: UTF-8, as Kotlin's `ResponseBody.string()` without a charset, read
/// leniently (a malformed sequence becomes U+FFFD, as on the JVM); the parser then decides whether
/// the text can be read at all (`CatalogAnswerError`).
func catalogText(_ body: Data) -> String {
    String(decoding: body, as: UTF8.self)
}

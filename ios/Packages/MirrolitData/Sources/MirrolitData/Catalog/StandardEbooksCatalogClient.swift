import Foundation
import MirrolitCore

/// Standard Ebooks' public listing (Kotlin `StandardEbooksCatalogClient`; the OPDS feed is for
/// patrons only). One page only (`hasNext` is false, `page` is ignored); the EPUB is fetched from
/// the book's own address.
public struct StandardEbooksCatalogClient: CatalogSourceClient {
    public let source: CatalogSource = .standardEbooks
    private let transport: any CatalogTransport

    public init(transport: any CatalogTransport) {
        self.transport = transport
    }

    public func search(_ query: String, page: Int) async throws -> CatalogPage {
        let body = try await catalogCall(source) { try await transport.get(StandardEbooksListing.searchURL(query)) }
        return CatalogPage(books: try StandardEbooksListing.books(fromHTML: catalogText(body)), hasNext: false)
    }

    public func downloadEpub(_ book: CatalogBook, to file: URL) async throws {
        try await catalogCall(source) { try await transport.download(book.epubUrl, to: file) }
    }
}

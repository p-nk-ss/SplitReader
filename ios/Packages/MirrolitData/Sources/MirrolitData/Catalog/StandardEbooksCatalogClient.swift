import Foundation
import MirrolitCore

/// Standard Ebooks' public listing (Kotlin `StandardEbooksCatalogClient`; the OPDS feed is for
/// patrons only). One page only (`hasNext` is false, `page` is ignored). It lists only: the site
/// answers a book download with a human check, so the reader gets the EPUB in the browser.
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
}

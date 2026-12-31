import Foundation
import MirrolitCore

/// The Gutenberg tab's fallback while gutenberg.org is down (Kotlin `GutendexCatalogClient`):
/// metadata from Gutendex, files from the gutenberg.pglaf.org mirror. Same source and ids as
/// `GutenbergCatalogClient`, so a book listed by either is the same book. Only the Gutenberg
/// failover calls it.
public struct GutendexCatalogClient: CatalogDownloadClient {
    public let source: CatalogSource = .gutenberg
    private let transport: any CatalogTransport

    public init(transport: any CatalogTransport) {
        self.transport = transport
    }

    public func search(_ query: String, page: Int) async throws -> CatalogPage {
        let body = try await catalogCall(source) {
            try await transport.get(GutendexAnswer.booksURL(search: query, page: page))
        }
        return try GutendexAnswer.page(fromJSON: body)
    }

    /// Always the mirror's file, whichever backend listed the book.
    public func downloadEpub(_ book: CatalogBook, to file: URL) async throws {
        try await catalogCall(source) {
            try await transport.download(GutendexAnswer.mirrorEpubURL(id: book.id), to: file)
        }
    }
}

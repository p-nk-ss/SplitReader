import Foundation
import MirrolitCore

/// Every catalog source behind one door (Kotlin `CatalogRepositoryImpl`): routes each call to the
/// client of the source asked for (`book.source` for a download); the networking and parsing live
/// in the clients.
public struct CatalogRepositoryImpl: CatalogRepository {
    private let clients: [CatalogSource: any CatalogSourceClient]

    /// One client per source; a second client for the same source is a programming error.
    public init(clients: [any CatalogSourceClient]) {
        var bySource: [CatalogSource: any CatalogSourceClient] = [:]
        for client in clients {
            precondition(bySource[client.source] == nil, "Two catalog clients for \(client.source)")
            bySource[client.source] = client
        }
        self.clients = bySource
    }

    public func search(_ query: String, source: CatalogSource, page: Int) async throws -> CatalogPage {
        try await client(source).search(query, page: page)
    }

    public func downloadEpub(_ book: CatalogBook, to file: URL) async throws {
        guard let client = try client(book.source) as? any CatalogDownloadClient
        else { throw CatalogNoFileError(source: book.source) }
        try await client.downloadEpub(book, to: file)
    }

    /// Kotlin `error("No catalog client registered for $source")`: thrown, so the screen shows
    /// "Search failed" / "Download failed" rather than the app stopping.
    private func client(_ source: CatalogSource) throws -> any CatalogSourceClient {
        guard let client = clients[source] else { throw CatalogClientMissingError(source: source) }
        return client
    }
}

/// No client was registered for `source` (a composition mistake).
struct CatalogClientMissingError: Error, Equatable {
    let source: CatalogSource
}

/// A download was asked for a book of `source` that the app has no file address for: its source gives
/// books only in the browser. `OpenCatalogBookUseCase` never asks.
struct CatalogNoFileError: Error, Equatable {
    let source: CatalogSource
}

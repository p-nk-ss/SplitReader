import Foundation
import MirrolitCore

/// The catalog as the app wires it ("Differs from Android" 5): a book download survives a short
/// trip to the background, as an Offline HQ pack download does (`BackgroundPreparedProvider`).
///
/// Only the network part of "Read" runs inside background work: `downloadEpub`, not the import
/// that follows it (`OpenCatalogBookUseCase`). Searches (and the covers, which never pass through
/// here) are forwarded with no background task. The work ends with a cancellation check: a download
/// the system cut (its expiry cancels the body) ends cancelled even when the transport finished it
/// anyway, so the use case discards the temp file and adds no row. Background work itself says who
/// ended it: the caller's own cancel stays `CancellationError`; the system's cut
/// (`BackgroundWorkCutError`) is passed on as `CatalogDownloadCutError` (the use case's `.cut`),
/// which the Catalog starts again when the app returns.
struct BackgroundCatalogRepository: CatalogRepository {
    let inner: any CatalogRepository
    let background: any BackgroundWork

    /// The background task's name (no book, no URL).
    static let workName = "Catalog download"

    func search(_ query: String, source: CatalogSource, page: Int) async throws -> CatalogPage {
        try await inner.search(query, source: source, page: page)
    }

    func downloadEpub(_ book: CatalogBook, to file: URL) async throws {
        let inner = inner
        do {
            try await background.run(Self.workName) {
                try await inner.downloadEpub(book, to: file)
                try Task.checkCancellation()
            }
        } catch is BackgroundWorkCutError {
            throw CatalogDownloadCutError()
        }
    }
}

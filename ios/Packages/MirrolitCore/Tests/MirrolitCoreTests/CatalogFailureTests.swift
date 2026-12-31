import Foundation
import Testing
@testable import MirrolitCore

/// Why a catalog call failed (`CatalogFailureKind`, the three kinds of Kotlin
/// `FailoverGutenbergClient.failureKind`) and what the reader is told (`CatalogMessages`).
@Suite struct CatalogFailureTests {

    static let offlineCodes: [URLError.Code] = [
        .notConnectedToInternet, .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost,
        .internationalRoamingOff, .dataNotAllowed,
    ]

    static let unreachableCodes: [URLError.Code] = [
        .timedOut, .networkConnectionLost, .secureConnectionFailed, .serverCertificateHasBadDate,
        .serverCertificateUntrusted, .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid,
        .clientCertificateRejected, .clientCertificateRequired, .badServerResponse, .cannotParseResponse,
    ]

    @Test func aServerErrorIsUnavailable() {
        #expect(CatalogFailureKind.of(CatalogUnavailableError(source: .gutenberg)) == .unavailable)
    }

    @Test(arguments: offlineCodes)
    func noNetworkIsOffline(_ code: URLError.Code) {
        #expect(CatalogFailureKind.of(URLError(code)) == .offline)
    }

    @Test(arguments: unreachableCodes)
    func aBrokenConnectionIsUnreachable(_ code: URLError.Code) {
        #expect(CatalogFailureKind.of(URLError(code)) == .unreachable)
    }

    @Test func anythingElseHasNoKind() {
        #expect(CatalogFailureKind.of(URLError(.cancelled)) == nil)
        #expect(CatalogFailureKind.of(CancellationError()) == nil)
        #expect(CatalogFailureKind.of(CatalogHTTPError(status: 404)) == nil)
        #expect(CatalogFailureKind.of(CatalogAnswerError()) == nil)
    }

    @Test func eachKindHasItsOwnText() {
        let unavailable = "This catalog is temporarily unavailable. Try again later."
        #expect(CatalogMessages.text(for: CatalogUnavailableError(source: .standardEbooks), .search) == unavailable)
        #expect(CatalogMessages.text(for: CatalogUnavailableError(source: .gutenberg), .download) == unavailable)
        #expect(CatalogMessages.text(for: URLError(.notConnectedToInternet), .search) == "No internet connection.")
        #expect(CatalogMessages.text(for: URLError(.timedOut), .download)
            == "Couldn't reach the catalog. Check your connection and try again.")
    }

    @Test func aWebPageInsteadOfTheBookHasItsOwnTextAndNoKind() {
        #expect(CatalogMessages.text(for: CatalogNotABookError(), .download)
            == "The catalog sent a web page instead of the book. Try again later.")
        #expect(CatalogFailureKind.of(CatalogNotABookError()) == nil, "not an outage: no fallback")
    }

    @Test func anHTTPStatusIsNamedWithTheAction() {
        #expect(CatalogMessages.text(for: CatalogHTTPError(status: 404), .search) == "Search failed: HTTP 404")
        #expect(CatalogMessages.text(for: CatalogHTTPError(status: 404), .download) == "Download failed: HTTP 404")
    }

    @Test func anythingElseIsThePlainFailure() {
        #expect(CatalogMessages.text(for: CatalogAnswerError(), .search) == "Search failed")
        #expect(CatalogMessages.text(for: URLError(.cancelled), .download) == "Download failed")
    }
}

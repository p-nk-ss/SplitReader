import Foundation

/// Why a catalog call failed, in the three kinds of Kotlin `FailoverGutenbergClient.failureKind`
/// (the Gutenberg failover falls back on any of them). nil is anything else: an HTTP 4xx, an
/// answer that cannot be read, a cancellation, a bug.
public enum CatalogFailureKind: Sendable {
    /// The source answered HTTP 5xx (`CatalogUnavailableError`).
    case unavailable
    /// No network: no route, no DNS, the connection refused.
    case offline
    /// The network is there but the call broke: a timeout, a reset, a broken stream, TLS.
    case unreachable

    public static func of(_ error: any Error) -> CatalogFailureKind? {
        if error is CatalogUnavailableError { return .unavailable }
        guard let urlError = error as? URLError else { return nil }
        switch urlError.code {
        case .notConnectedToInternet, .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost,
             .internationalRoamingOff, .dataNotAllowed:
            return .offline
        case .timedOut, .networkConnectionLost, .secureConnectionFailed, .serverCertificateHasBadDate,
             .serverCertificateUntrusted, .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid,
             .clientCertificateRejected, .clientCertificateRequired, .badServerResponse, .cannotParseResponse:
            return .unreachable
        default:
            return nil
        }
    }
}

/// A book download the system cut while the app was in the background (its background time ran
/// out), told apart from a cancel by its caller and from a network or server error: the one
/// failure the Catalog starts again by itself, once, when the app returns (the user's answer of
/// 2026-12-19). Thrown by the app's background decorator of `CatalogRepository.downloadEpub`.
public struct CatalogDownloadCutError: Error, Equatable, Sendable {
    public init() {}
}

/// A download answered with something that is no ZIP, so no EPUB: a login, donation or human-check page
/// sent with a 2xx. Nothing of it is kept, and it is not a crash report.
public struct CatalogNotABookError: Error, Equatable, Sendable {
    public init() {}
}

/// What the reader is told when a search or a download fails: fixed English texts, never the
/// platform's error text and never a URL. The unavailable text names no source (the Gutenberg tab
/// is labelled "Classics").
public enum CatalogMessages {
    public enum Action: Sendable { case search, download }

    /// A book's page could not be opened.
    public static let noBrowser = "No browser is available to open this page."

    public static func text(for error: any Error, _ action: Action) -> String {
        switch CatalogFailureKind.of(error) {
        case .unavailable: return "This catalog is temporarily unavailable. Try again later."
        case .offline: return "No internet connection."
        case .unreachable: return "Couldn't reach the catalog. Check your connection and try again."
        case nil: break
        }
        if error is CatalogNotABookError {
            return "The catalog sent a web page instead of the book. Try again later."
        }
        let failed = action == .search ? "Search failed" : "Download failed"
        if let http = error as? CatalogHTTPError { return "\(failed): HTTP \(http.status)" }
        return failed
    }
}

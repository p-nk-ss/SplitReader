import Foundation
import MirrolitCore

/// The online engines' one door to the network (Android: the shared `OkHttpClient` behind Retrofit),
/// so engine tests drive it with scripted answers.
public protocol HTTPTransport: Sendable {
    /// The body of a 2xx answer; a non-2xx throws `TranslationHTTPError(status:reason:)`; a transport
    /// failure throws `URLError`; a cancelled call throws `CancellationError`.
    func send(_ request: URLRequest) async throws -> Data
}

/// `HTTPTransport` on `URLSession`.
///
/// Key safety: a request's headers (Google's, DeepL's and Azure's carry the key) and its URL never
/// reach an error. A `URLError` from the session carries the failing URL in its `userInfo`, so
/// it is rethrown as a fresh `URLError` with the same code and nothing else; a non-2xx is its status
/// and a fixed reason phrase, never the body; and no redirect is followed, so a key header never goes
/// to a host it was not written for (none of the four services redirects; a 3xx reads as its HTTP
/// error — Quick Translate reports it as its rate limit, 429).
///
/// The body is read as it arrives and refused once it passes `maxBodyBytes`, so a huge answer never
/// sits in memory whole.
public struct URLSessionTransport: HTTPTransport {
    /// The largest answer body read (2 MB); a larger one is refused with `bodyTooLarge`.
    static let maxBodyBytes = 2 * 1024 * 1024
    /// The error for an answer over `maxBodyBytes`.
    static let bodyTooLarge = OnlineAnswerError("The translator's answer is too large")

    private let session: URLSession

    public init(session: URLSession = URLSessionTransport.productionSession()) {
        self.session = session
    }

    /// Ephemeral (nothing written to disk by the session), no cache, no cookies, a 30 s request
    /// timeout. `URLSession` has no separate connect timeout: the 30 s idle timeout bounds the connect
    /// too (Android: connect 15 s, read 30 s). The idle timeout restarts with every byte, so a whole
    /// request is also limited to 120 s (`URLSession`'s own default is seven days): a server that
    /// trickles its answer cannot hold a paragraph for longer.
    public static func productionSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 120
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        return URLSession(configuration: configuration)
    }

    public func send(_ request: URLRequest) async throws -> Data {
        do {
            return try await receive(request)
        } catch let error as TranslationHTTPError {
            throw error
        } catch let error as OnlineAnswerError {
            throw error
        } catch {
            // URLSession reports a cancelled task as URLError(.cancelled); the caller sees cancellation.
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            // Only the code survives: the session's userInfo names the failing URL.
            throw URLError((error as? URLError)?.code ?? .unknown)
        }
    }

    private func receive(_ request: URLRequest) async throws -> Data {
        let (bytes, response) = try await session.bytes(for: request, delegate: RefuseRedirects.shared)
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200...299).contains(http.statusCode) else {
            throw TranslationHTTPError(status: http.statusCode, reason: Self.reasonPhrase(http.statusCode))
        }
        if http.expectedContentLength > Int64(Self.maxBodyBytes) { throw Self.bodyTooLarge }

        var body = Data()
        var iterator = bytes.makeAsyncIterator()
        while let byte = try await iterator.next() {
            if body.count == Self.maxBodyBytes { throw Self.bodyTooLarge }
            body.append(byte)
        }
        try Task.checkCancellation()
        return body
    }

    /// The English reason phrase for `status` (Android: OkHttp's `message()`, the server's status
    /// line). A fixed table: `HTTPURLResponse.localizedString(forStatusCode:)` follows the device's
    /// language. "" for a status not listed.
    static func reasonPhrase(_ status: Int) -> String {
        switch status {
        case 301: "Moved Permanently"
        case 302: "Found"
        case 303: "See Other"
        case 307: "Temporary Redirect"
        case 308: "Permanent Redirect"
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 402: "Payment Required"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 408: "Request Timeout"
        case 413: "Payload Too Large"
        case 414: "URI Too Long"
        case 415: "Unsupported Media Type"
        case 429: "Too Many Requests"
        case 500: "Internal Server Error"
        case 501: "Not Implemented"
        case 502: "Bad Gateway"
        case 503: "Service Unavailable"
        case 504: "Gateway Timeout"
        default: ""
        }
    }
}

/// Refuses every redirect: the 3xx answer itself is then the response.
private final class RefuseRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    static let shared = RefuseRedirects()

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        nil
    }
}

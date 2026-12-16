import Foundation
import MirrolitCore

/// The catalog clients' one door to the network (Android: the catalog's `OkHttpClient`), so client
/// tests drive it with scripted answers.
public protocol CatalogTransport: Sendable {
    /// The body of a 2xx answer. Non-2xx throws `CatalogHTTPError`; a transport failure throws `URLError`
    /// (code only); a cancelled call throws `CancellationError`.
    func get(_ url: URL) async throws -> Data
    /// Streams a 2xx answer's body into `file` (created or replaced). Same errors; on any error `file` does not exist.
    func download(_ url: URL, to file: URL) async throws
}

/// An answer body over the transport's cap (by its `Content-Length` or by the bytes counted while
/// reading). The reader sees "Search failed" / "Download failed" (`CatalogMessages`' "anything else").
public struct CatalogTooLargeError: Error, Equatable, Sendable {
    public init() {}
}

/// `CatalogTransport` on `URLSession`.
///
/// Unlike the translators' `URLSessionTransport`, redirects are followed (gutenberg.org's
/// `…epub.images` answers 302): a catalog request sets only the User-Agent and a fixed
/// Accept-Language, so nothing secret or personal goes to the host it is sent on to. A `URLError` from the session names the failing URL in its
/// `userInfo`, so it is rethrown as a fresh `URLError` with the same code only; a non-2xx is its
/// status only, never the body.
public struct URLSessionCatalogTransport: CatalogTransport {
    /// Set on every catalog request.
    public static let userAgent = "Mirrolit/1.0 (+https://github.com/p-nk-ss/SplitReader)"
    /// Pinned on every catalog request: when a request does not set it, URLSession's loader sends the
    /// device's preferred languages, which would tell the catalog something about the reader. The
    /// listings are not localised, so a fixed "en" changes no answer. The loader's generic `Accept`
    /// and `Accept-Encoding` say nothing about the device and are left to it.
    public static let acceptLanguage = "en"
    /// The largest listing (feed, JSON, HTML page) read.
    public static let maxTextBytes = 8 * 1024 * 1024
    /// The largest book file downloaded.
    public static let maxBookBytes: Int64 = 200 * 1024 * 1024
    /// A download is written to its file in chunks of at most this many bytes.
    static let chunkSize = 64 * 1024

    private let session: URLSession
    private let textCap: Int
    private let bookCap: Int64
    /// Called after each write to a download's file, with the bytes written so far.
    private let onWrite: @Sendable (Int64) -> Void

    public init(session: URLSession = URLSessionCatalogTransport.productionSession()) {
        self.init(session: session, maxTextBytes: Self.maxTextBytes, maxBookBytes: Self.maxBookBytes)
    }

    /// Tests inject small caps, and `onWrite` to learn that a download's file holds bytes.
    init(session: URLSession, maxTextBytes: Int, maxBookBytes: Int64,
         onWrite: @escaping @Sendable (Int64) -> Void = { _ in }) {
        self.session = session
        self.textCap = maxTextBytes
        self.bookCap = maxBookBytes
        self.onWrite = onWrite
    }

    /// Ephemeral (nothing written to disk by the session), no cookies, no URL cache, a 30 s request
    /// (idle) timeout and 300 s for a whole request. Redirects are followed (the session's default);
    /// ATS refuses plain http.
    public static func productionSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 300
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        return URLSession(configuration: configuration)
    }

    public func get(_ url: URL) async throws -> Data {
        try await mappingErrors {
            let bytes = try await open(url, cap: Int64(textCap))
            defer { bytes.task.cancel() }
            var body = Data()
            for try await byte in bytes {
                if body.count == textCap { throw CatalogTooLargeError() }
                body.append(byte)
            }
            try Task.checkCancellation()
            return body
        }
    }

    public func download(_ url: URL, to file: URL) async throws {
        do {
            try await mappingErrors { try await stream(url, to: file) }
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
    }

    private func stream(_ url: URL, to file: URL) async throws {
        let bytes = try await open(url, cap: bookCap)
        defer { bytes.task.cancel() }
        guard FileManager.default.createFile(atPath: file.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }

        var buffer = Data()
        buffer.reserveCapacity(Self.chunkSize)
        var total: Int64 = 0
        for try await byte in bytes {
            if total == bookCap { throw CatalogTooLargeError() }
            buffer.append(byte)
            total += 1
            if buffer.count == Self.chunkSize {
                try Task.checkCancellation()
                try handle.write(contentsOf: buffer)
                buffer.removeAll(keepingCapacity: true)
                onWrite(total)
            }
        }
        try Task.checkCancellation()
        try handle.write(contentsOf: buffer)
        onWrite(total)
    }

    /// Sends the GET and checks the answer's head: a 2xx whose announced length is within `cap`.
    private func open(_ url: URL, cap: Int64) async throws -> URLSession.AsyncBytes {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(Self.acceptLanguage, forHTTPHeaderField: "Accept-Language")
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else {
            bytes.task.cancel()
            throw URLError(.badServerResponse)
        }
        guard (200...299).contains(http.statusCode) else {
            bytes.task.cancel()
            throw CatalogHTTPError(status: http.statusCode)
        }
        if http.expectedContentLength > cap {
            bytes.task.cancel()
            throw CatalogTooLargeError()
        }
        return bytes
    }

    /// Cancellation reads as `CancellationError` (URLSession reports a cancelled task as
    /// `URLError(.cancelled)`); a `URLError` keeps its code only (its userInfo names the URL); the
    /// transport's own errors and file errors pass through.
    private func mappingErrors<T>(_ body: () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch let error as CatalogHTTPError {
            throw error
        } catch let error as CatalogTooLargeError {
            throw error
        } catch {
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            if let urlError = error as? URLError { throw URLError(urlError.code) }
            throw error
        }
    }
}

import Foundation

/// The one seam between the pack store and the network (`data/bergamot/PackFetcher.kt`), so store
/// tests drive it with byte arrays.
public protocol PackFetcher: Sendable {
    /// Streams `url` from byte `offset` (asking for `Range: bytes=<offset>-` when offset > 0).
    /// `onStart` is called once, after the response was accepted and before any chunk, with the
    /// bytes still to come when the server says (nil otherwise). `onChunk` receives the body in
    /// order. Returns the bytes delivered by this call.
    func fetch(_ url: URL, offset: Int64, onStart: @Sendable (_ expectedLength: Int64?) -> Void,
               onChunk: @Sendable (Data) async throws -> Void) async throws -> Int64
}

/// A resumed fetch was answered with something other than 206: the server sent the whole file (or
/// not the part asked for), so appending it would corrupt the part file. The caller restarts from 0.
public struct RangeNotSupported: Error, Equatable, Sendable, CustomStringConvertible {
    public init() {}
    public var description: String { "server ignored Range" }
}

/// A non-2xx answer. The description names the status and the URL's host and path only — never a
/// query string (it may carry a signature).
public struct PackHTTPError: Error, Equatable, Sendable, CustomStringConvertible {
    public let status: Int
    public let url: URL

    public init(status: Int, url: URL) {
        self.status = status
        self.url = url
    }

    public var description: String { "HTTP \(status) for \(url.host ?? "")\(url.path)" }
}

/// `OkHttpPackFetcher.kt` on `URLSession`. The store has no stall detector of its own, so the
/// session's request timeout (30 s in `productionSession()`) is what bounds a silent connection.
///
/// Errors: `PackHTTPError`, `RangeNotSupported`, `URLError` (the network, and a URL that is not
/// https, refused before any request) and `CancellationError` pass through unchanged, as do errors
/// thrown by `onChunk`.
public struct URLSessionPackFetcher: PackFetcher {
    /// The body is handed over in chunks of at most this many bytes.
    static let chunkSize = 64 * 1024

    private let session: URLSession

    public init(session: URLSession) {
        self.session = session
    }

    /// Ephemeral (nothing written to disk by the session), a 30 s request timeout, no cache.
    public static func productionSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }

    public func fetch(_ url: URL, offset: Int64, onStart: @Sendable (_ expectedLength: Int64?) -> Void,
                      onChunk: @Sendable (Data) async throws -> Void) async throws -> Int64 {
        guard url.scheme?.lowercased() == "https" else { throw URLError(.unsupportedURL) }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        // The packs are stored gzipped; the bytes must arrive as stored, never decoded on the way.
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if offset > 0 { request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range") }
        do {
            return try await stream(request, offset: offset, onStart: onStart, onChunk: onChunk)
        } catch {
            // URLSession reports a cancelled task as URLError(.cancelled); the caller sees cancellation.
            if Task.isCancelled { throw CancellationError() }
            throw error
        }
    }

    private func stream(_ request: URLRequest, offset: Int64, onStart: @Sendable (Int64?) -> Void,
                        onChunk: @Sendable (Data) async throws -> Void) async throws -> Int64 {
        let (bytes, response) = try await session.bytes(for: request)
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200...299).contains(http.statusCode) else { throw PackHTTPError(status: http.statusCode, url: request.url!) }
        // A server ignoring Range replies 200 with the whole body; the caller must then restart from 0.
        if offset > 0 && http.statusCode != 206 { throw RangeNotSupported() }
        onStart(http.expectedContentLength >= 0 ? http.expectedContentLength : nil)

        var buffer: [UInt8] = []
        buffer.reserveCapacity(Self.chunkSize)
        var total: Int64 = 0
        func flush() async throws {
            guard !buffer.isEmpty else { return }
            try Task.checkCancellation()
            try await onChunk(Data(buffer))
            total += Int64(buffer.count)
            buffer.removeAll(keepingCapacity: true)
        }
        var iterator = bytes.makeAsyncIterator()
        while true {
            let byte: UInt8?
            do {
                byte = try await iterator.next()
            } catch let error as URLError where !Task.isCancelled {
                // A cut connection: what arrived is handed over so the store can resume after it.
                try await flush()
                throw error
            }
            guard let byte else { break }
            buffer.append(byte)
            if buffer.count == Self.chunkSize { try await flush() }
        }
        try await flush()
        return total
    }
}

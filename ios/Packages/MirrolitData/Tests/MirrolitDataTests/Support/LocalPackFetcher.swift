import Foundation
import MirrolitData
import Synchronization

/// Serves local files gzip-compressed (with zlib, as the bucket stores them) under the URLs a test
/// manifest names, like a server that honours `Range`: a fetch from `offset` gets the rest of the
/// body (206), a range at or past the end gets 416, `onStart` hears the bytes still to come. Bodies
/// are compressed once, on first use. Records every fetch.
final class LocalPackFetcher: PackFetcher {
    static let chunkSize = 64 * 1024

    private let files: [String: URL]
    private let bodies = Mutex<[String: Data]>([:])
    private let calls = Mutex<[(url: String, offset: Int64, bytes: Int64)]>([])

    /// `files`: URL string → the local file served (compressed) for it.
    init(files: [String: URL]) {
        self.files = files
    }

    /// The gzip body served for `url`.
    func body(_ url: String) throws -> Data {
        if let known = bodies.withLock({ $0[url] }) { return known }
        guard let file = files[url] else { throw URLError(.fileDoesNotExist) }
        let body = GunzipTests.gzip(try Data(contentsOf: file))
        bodies.withLock { $0[url] = body }
        return body
    }

    var fetchCount: Int { calls.withLock { $0.count } }
    var bytesServed: Int64 { calls.withLock { $0.reduce(0) { $0 + $1.bytes } } }

    func fetch(_ url: URL, offset: Int64, onStart: @Sendable (_ expectedLength: Int64?) -> Void,
               onChunk: @Sendable (Data) async throws -> Void) async throws -> Int64 {
        guard files[url.absoluteString] != nil else { throw PackHTTPError(status: 404, url: url) }
        let body = try body(url.absoluteString)
        if offset > 0 && offset >= Int64(body.count) { throw PackHTTPError(status: 416, url: url) }
        onStart(Int64(body.count) - offset)
        var index = Int(offset)
        var sent: Int64 = 0
        defer { calls.withLock { $0.append((url.absoluteString, offset, sent)) } }
        while index < body.count {
            try Task.checkCancellation()
            let end = min(index + Self.chunkSize, body.count)
            try await onChunk(body.subdata(in: index..<end))
            sent += Int64(end - index)
            index = end
        }
        return sent
    }
}

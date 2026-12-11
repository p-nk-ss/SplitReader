#if DEBUG
import Foundation
import MirrolitData
import Synchronization
import zlib

/// `-debugPacks <folder>` (Debug builds only): Offline HQ's packs served from a local folder instead
/// of the network, so the app translates on a simulator with no network. The layout is
/// `ios/tools/bergamot/packs`' (`fetch-pack.sh`): `<folder>/<src><tgt>/` holding `model.bin`,
/// `vocab.spm` (or `vocab.trg.spm` beside it for split vocabularies) and `lex.s2t.bin`.
///
/// A manifest URL names its pair by the folder `models/<src>-<tgt>/` and its file by the file-name
/// pattern (`model.*` → `model.bin`, `vocab.*` / `srcvocab.*` → `vocab.spm`, `trgvocab.*` →
/// `vocab.trg.spm`, `lex.*` → `lex.s2t.bin`). Each file is served gzip-compressed, as the bucket
/// stores it (compressed once, on first use), like a server that honours `Range`: a fetch from
/// `offset` gets the rest, a range at or past the end is a 416. A URL it cannot map, or a pair or
/// file the folder does not have, fails as the network does (a `URLError`).
final class DebugPackFetcher: PackFetcher {
    static let chunkSize = 64 * 1024

    private let folder: URL
    /// `-debugPackDelay`: how long a pack's model file waits before it is served (once per fetch of
    /// it), so a download lasts long enough to be seen; zero serves at once.
    let delay: Duration
    private let sleep: @Sendable (Duration) async throws -> Void
    private let compress: @Sendable (Data) throws -> Data
    /// Each file's body, compressed once: a second fetch of a file being compressed awaits the same task.
    private let bodies = Mutex<[URL: Task<Data, any Error>]>([:])

    /// `delay`: see the property; `sleep`: tests record it. `compress`: tests count or slow it; the
    /// app uses `gzip`.
    init(
        folder: URL, delay: Duration = .zero,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        compress: @escaping @Sendable (Data) throws -> Data = DebugPackFetcher.gzip
    ) {
        self.folder = folder
        self.delay = delay
        self.sleep = sleep
        self.compress = compress
    }

    /// The local file a manifest URL stands for, or nil when the URL does not name one.
    func localFile(for url: URL) -> URL? {
        let components = url.pathComponents
        guard let pair = components.first(where: { $0.wholeMatch(of: /[a-z]{2}-[a-z]{2}/) != nil }) else { return nil }
        let kind: String
        switch url.lastPathComponent.split(separator: ".").first {
        case "model": kind = "model.bin"
        case "vocab", "srcvocab": kind = "vocab.spm"
        case "trgvocab": kind = "vocab.trg.spm"
        case "lex": kind = "lex.s2t.bin"
        default: return nil
        }
        return folder
            .appendingPathComponent(pair.replacingOccurrences(of: "-", with: ""), isDirectory: true)
            .appendingPathComponent(kind)
    }

    /// The gzip body served for `url`; only the compressed bytes are kept. A file that cannot be
    /// read is not remembered (the next fetch tries again).
    func body(_ url: URL) async throws -> Data {
        guard let file = localFile(for: url) else { throw URLError(.fileDoesNotExist) }
        let compress = compress
        let task = bodies.withLock { bodies in
            if let known = bodies[file] { return known }
            let task = Task<Data, any Error> {
                let raw: Data
                do {
                    raw = try Data(contentsOf: file)
                } catch {
                    throw URLError(.fileDoesNotExist)
                }
                return try compress(raw)
            }
            bodies[file] = task
            return task
        }
        do {
            return try await task.value
        } catch {
            bodies.withLock { if $0[file] == task { $0[file] = nil } }
            throw error
        }
    }

    func fetch(_ url: URL, offset: Int64, onStart: @Sendable (_ expectedLength: Int64?) -> Void,
               onChunk: @Sendable (Data) async throws -> Void) async throws -> Int64 {
        if delay > .zero, localFile(for: url)?.lastPathComponent == "model.bin" { try await sleep(delay) }
        let body = try await body(url)
        if offset > 0 && offset >= Int64(body.count) { throw PackHTTPError(status: 416, url: url) }
        onStart(Int64(body.count) - offset)
        var index = Int(offset)
        var sent: Int64 = 0
        while index < body.count {
            try Task.checkCancellation()
            let end = min(index + Self.chunkSize, body.count)
            try await onChunk(body.subdata(in: index..<end))
            sent += Int64(end - index)
            index = end
        }
        return sent
    }

    /// `data` as one gzip member (zlib).
    static func gzip(_ data: Data) throws -> Data {
        // zlib keeps a pointer back to its stream, so the stream must not move.
        let stream = UnsafeMutablePointer<z_stream>.allocate(capacity: 1)
        stream.initialize(to: z_stream())
        defer { stream.deallocate() }
        guard deflateInit2_(stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, 16 + MAX_WBITS, 8, Z_DEFAULT_STRATEGY,
                            zlibVersion(), Int32(MemoryLayout<z_stream>.size)) == Z_OK
        else { throw URLError(.cannotDecodeContentData) }
        defer { deflateEnd(stream) }
        var output = Data(count: Int(deflateBound(stream, uLong(data.count))) + 64)
        // zlib does not write through next_in: the input is read in place, never copied.
        let produced = data.withUnsafeBytes { inBuffer in
            output.withUnsafeMutableBytes { outBuffer -> Int? in
                stream.pointee.next_in = UnsafeMutablePointer(mutating: inBuffer.bindMemory(to: Bytef.self).baseAddress)
                stream.pointee.avail_in = uInt(inBuffer.count)
                stream.pointee.next_out = outBuffer.bindMemory(to: Bytef.self).baseAddress
                stream.pointee.avail_out = uInt(outBuffer.count)
                guard deflate(stream, Z_FINISH) == Z_STREAM_END else { return nil }
                return outBuffer.count - Int(stream.pointee.avail_out)
            }
        }
        guard let produced else { throw URLError(.cannotDecodeContentData) }
        // Only the compressed bytes are kept (a slice would keep the whole bound-sized buffer).
        return output.withUnsafeBytes { Data(bytes: $0.baseAddress!, count: produced) }
    }
}
#endif

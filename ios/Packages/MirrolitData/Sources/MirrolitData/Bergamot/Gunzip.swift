import Foundation
import zlib

/// A gzip file that does not inflate: not gzip, damaged, cut short, or followed by bytes that are
/// not another gzip member.
public struct GunzipError: Error, Equatable, Sendable, CustomStringConvertible {
    public let message: String
    public var description: String { "gunzip: \(message)" }
}

/// Streams a gzip file into its uncompressed form (the pack store's `GZIPInputStream` copy).
public enum Gunzip {
    static let bufferSize = 64 * 1024

    /// Inflates `source` into `destination`, 64 KiB at a time (a pack is never held in memory). The
    /// output goes to a temporary sibling first and is moved into place only when the whole input
    /// inflated; on any failure the destination does not exist afterwards (a file already there is
    /// removed first). Concatenated gzip members are inflated in full; anything else after the last
    /// member throws. `isCancelled` is asked before each input chunk; true throws `CancellationError`.
    public static func inflate(from source: URL, to destination: URL, isCancelled: () -> Bool) throws {
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: destination.path) { try fileManager.removeItem(at: destination) }
        let temporary = destination.deletingLastPathComponent()
            .appendingPathComponent(destination.lastPathComponent + ".inflating")
        if fileManager.fileExists(atPath: temporary.path) { try fileManager.removeItem(at: temporary) }
        do {
            let input = try FileHandle(forReadingFrom: source)
            defer { try? input.close() }
            guard fileManager.createFile(atPath: temporary.path, contents: nil) else {
                throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: temporary.path])
            }
            let output = try FileHandle(forWritingTo: temporary)
            defer { try? output.close() }
            try inflate(input, into: output, isCancelled: isCancelled)
            try output.synchronize()
            try fileManager.moveItem(at: temporary, to: destination)
        } catch {
            try? fileManager.removeItem(at: temporary)
            throw error
        }
    }

    private static func inflate(_ input: FileHandle, into output: FileHandle, isCancelled: () -> Bool) throws {
        // zlib keeps a pointer back to its stream, so the stream must not move: allocated, not a local.
        let stream = UnsafeMutablePointer<z_stream>.allocate(capacity: 1)
        stream.initialize(to: z_stream())
        defer { stream.deallocate() }
        // 16 + MAX_WBITS: a gzip header and trailer (CRC and length checked by zlib), not raw zlib.
        guard inflateInit2_(stream, 16 + MAX_WBITS, zlibVersion(), Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw GunzipError(message: "inflateInit2 failed")
        }
        defer { inflateEnd(stream) }

        let inBuffer = UnsafeMutablePointer<Bytef>.allocate(capacity: bufferSize)
        defer { inBuffer.deallocate() }
        let outBuffer = UnsafeMutablePointer<Bytef>.allocate(capacity: bufferSize)
        defer { outBuffer.deallocate() }

        var memberEnded = false
        while true {
            if stream.pointee.avail_in == 0 {
                if isCancelled() { throw CancellationError() }
                guard let chunk = try input.read(upToCount: bufferSize), !chunk.isEmpty else { break }
                chunk.copyBytes(to: inBuffer, count: chunk.count)
                stream.pointee.next_in = inBuffer
                stream.pointee.avail_in = uInt(chunk.count)
            }
            if memberEnded {
                // More input after a member: it must be another member (zlib rejects anything else).
                guard inflateReset(stream) == Z_OK else { throw GunzipError(message: "inflateReset failed") }
                memberEnded = false
            }
            var status: Int32
            repeat {
                stream.pointee.next_out = outBuffer
                stream.pointee.avail_out = uInt(bufferSize)
                status = zlib.inflate(stream, Z_NO_FLUSH)
                switch status {
                case Z_OK, Z_STREAM_END, Z_BUF_ERROR: break
                default:
                    let reason = stream.pointee.msg.map { String(cString: $0) } ?? "zlib error \(status)"
                    throw GunzipError(message: reason)
                }
                let produced = bufferSize - Int(stream.pointee.avail_out)
                if produced > 0 { try output.write(contentsOf: Data(bytes: outBuffer, count: produced)) }
            } while stream.pointee.avail_out == 0 && status != Z_STREAM_END
            if status == Z_STREAM_END { memberEnded = true }
        }
        // An empty file never starts a member; a cut file never ends one.
        guard memberEnded else { throw GunzipError(message: "unexpected end of the gzip stream") }
    }
}

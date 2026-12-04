import Foundation
import Testing
import zlib
@testable import MirrolitData

/// Every pack file arrives gzipped; a cut, damaged or substituted download must end in a thrown
/// error and no output file, never a half-written model.
struct GunzipTests {
    /// `data` as one gzip member, compressed with zlib here so the test does not trust `Gunzip`.
    static func gzip(_ data: Data) -> Data {
        // zlib keeps a pointer back to its stream, so the stream must not move.
        let stream = UnsafeMutablePointer<z_stream>.allocate(capacity: 1)
        stream.initialize(to: z_stream())
        defer { stream.deallocate() }
        precondition(deflateInit2_(stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, 16 + MAX_WBITS, 8, Z_DEFAULT_STRATEGY,
                                   zlibVersion(), Int32(MemoryLayout<z_stream>.size)) == Z_OK)
        defer { deflateEnd(stream) }
        var output = Data(count: Int(deflateBound(stream, uLong(data.count))) + 64)
        var input = data
        let produced = input.withUnsafeMutableBytes { inBuffer in
            output.withUnsafeMutableBytes { outBuffer in
                stream.pointee.next_in = inBuffer.bindMemory(to: Bytef.self).baseAddress
                stream.pointee.avail_in = uInt(inBuffer.count)
                stream.pointee.next_out = outBuffer.bindMemory(to: Bytef.self).baseAddress
                stream.pointee.avail_out = uInt(outBuffer.count)
                precondition(deflate(stream, Z_FINISH) == Z_STREAM_END)
                return outBuffer.count - Int(stream.pointee.avail_out)
            }
        }
        return output.prefix(produced)
    }

    private static func random(_ count: Int) -> Data {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<count).map { _ in UInt8.random(in: 0...255, using: &generator) })
    }

    /// Writes `bytes` to `in.gz`, inflates it to `out.bin` and returns the output URL.
    private func inflate(_ bytes: Data, in dir: URL, isCancelled: () -> Bool = { false }) throws -> URL {
        let source = dir.appendingPathComponent("in.gz")
        let destination = dir.appendingPathComponent("out.bin")
        try bytes.write(to: source)
        try Gunzip.inflate(from: source, to: destination, isCancelled: isCancelled)
        return destination
    }

    /// The folder holds only the input: no output, no temporary file left behind.
    private func expectOnlyInput(_ dir: URL) throws {
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["in.gz"])
    }

    @Test("a round trip of 1 MB of random bytes")
    func roundTrip() throws {
        let original = Self.random(1_000_000)
        try withTempDir { dir in
            let out = try inflate(Self.gzip(original), in: dir)
            #expect(try Data(contentsOf: out) == original)
            #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() == ["in.gz", "out.bin"])
        }
    }

    @Test("a truncated stream throws and leaves no output")
    func truncated() throws {
        let gz = Self.gzip(Self.random(300_000))
        try withTempDir { dir in
            #expect(throws: GunzipError.self) { try inflate(gz.prefix(gz.count - 100), in: dir) }
            try expectOnlyInput(dir)
        }
    }

    @Test("a file that is not gzip throws and leaves no output")
    func notGzip() throws {
        try withTempDir { dir in
            #expect(throws: GunzipError.self) { try inflate(Data("<html>Sign in</html>".utf8), in: dir) }
            try expectOnlyInput(dir)
        }
    }

    @Test("an empty file throws and leaves no output")
    func empty() throws {
        try withTempDir { dir in
            #expect(throws: GunzipError.self) { try inflate(Data(), in: dir) }
            try expectOnlyInput(dir)
        }
    }

    @Test("trailing garbage after the stream throws and leaves no output")
    func trailingGarbage() throws {
        try withTempDir { dir in
            #expect(throws: GunzipError.self) { try inflate(Self.gzip(Data("hello".utf8)) + Data("garbage".utf8), in: dir) }
            try expectOnlyInput(dir)
        }
    }

    @Test("concatenated members are inflated in full")
    func concatenated() throws {
        let first = Self.random(100_000)
        let second = Data("the second member".utf8)
        try withTempDir { dir in
            let out = try inflate(Self.gzip(first) + Self.gzip(second), in: dir)
            #expect(try Data(contentsOf: out) == first + second)
        }
    }

    @Test("cancellation between chunks throws CancellationError and leaves no output")
    func cancelled() throws {
        let gz = Self.gzip(Self.random(300_000))   // several 64 KiB input chunks
        var asked = 0
        try withTempDir { dir in
            #expect(throws: CancellationError.self) {
                try inflate(gz, in: dir, isCancelled: { asked += 1; return asked > 1 })
            }
            try expectOnlyInput(dir)
        }
        #expect(asked == 2, "checked before each chunk, stopped at the second")
    }

    @Test("a failure removes a destination that existed before")
    func replacesOldDestinationOnlyOnSuccess() throws {
        try withTempDir { dir in
            try Data("old".utf8).write(to: dir.appendingPathComponent("out.bin"))
            #expect(throws: GunzipError.self) { try inflate(Data("not gzip".utf8), in: dir) }
            try expectOnlyInput(dir)
            let out = try inflate(Self.gzip(Data("new".utf8)), in: dir)
            #expect(try Data(contentsOf: out) == Data("new".utf8))
        }
    }

    @Test("a stream inflating past maxBytes throws and leaves no output")
    func pastMaxBytes() throws {
        let original = Data(count: 300_000)   // zeros: a tiny gz that inflates far
        try withTempDir { dir in
            let source = dir.appendingPathComponent("in.gz")
            try Self.gzip(original).write(to: source)
            #expect(throws: GunzipError.outputTooLarge(299_999)) {
                try Gunzip.inflate(from: source, to: dir.appendingPathComponent("out.bin"), maxBytes: 299_999,
                                   isCancelled: { false })
            }
            try expectOnlyInput(dir)
        }
    }

    @Test("an output of exactly maxBytes inflates")
    func exactlyMaxBytes() throws {
        let original = Self.random(300_000)
        try withTempDir { dir in
            let source = dir.appendingPathComponent("in.gz")
            let destination = dir.appendingPathComponent("out.bin")
            try Self.gzip(original).write(to: source)
            try Gunzip.inflate(from: source, to: destination, maxBytes: 300_000, isCancelled: { false })
            #expect(try Data(contentsOf: destination) == original)
        }
    }

    @Test("a missing source throws")
    func missingSource() throws {
        try withTempDir { (dir: URL) throws in
            #expect(throws: (any Error).self) {
                try Gunzip.inflate(from: dir.appendingPathComponent("absent.gz"), to: dir.appendingPathComponent("out.bin"),
                                   isCancelled: { false })
            }
            #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
        }
    }
}

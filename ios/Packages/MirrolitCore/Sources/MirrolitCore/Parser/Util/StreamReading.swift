import Foundation

/// DoS backstop for decompressed / whole-file reads. Generous — legitimate illustrated books pass.
let MAX_DECOMPRESSED: Int64 = 300 * 1024 * 1024

/// `MAX_DECOMPRESSED` alone caps the *declared* budget, not what the device can hold: a growing
/// buffer doubles its backing storage as it nears the cap, so the step just below the cap briefly
/// needs the old storage (~budget/2) plus the new one (~budget) at once — about 1.5x the budget.
/// Dividing the memory limit down to a fraction keeps that worst-case transient inside it on every
/// device, while still capping at `MAX_DECOMPRESSED` on large-memory devices. `maxMemory` is
/// `ParserEnvironment.memoryLimit` (Android: `Runtime.maxMemory()`).
func effectiveMaxDecompressed(maxMemory: Int64) -> Int64 {
    min(MAX_DECOMPRESSED, maxMemory / HEAP_BUDGET_DIVISOR)
}

private let HEAP_BUDGET_DIVISOR: Int64 = 4

public extension ParserEnvironment {
    /// `effectiveMaxDecompressed` for this environment: the most text a parser reads -- and what
    /// the app passes as `ImportBookUseCase`'s `maxUnwrappedBytes` (an unwrapped `.fb2.zip` is read
    /// whole by the FB2 parser).
    var textBudget: Int64 { effectiveMaxDecompressed(maxMemory: memoryLimit) }
}

/// Per-`<binary>` cap for decoding one FB2 image (Fb2DocumentBuilder), tighter than
/// `effectiveMaxDecompressed`'s memory/4: decoding one binary transiently holds ~3.75x its own cap
/// (the accumulated text, its copy, the whitespace-stripped copy and the decoded bytes); memory/16
/// keeps that under ~24%.
func effectiveMaxBinaryBytes(maxMemory: Int64) -> Int64 {
    min(MAX_DECOMPRESSED, maxMemory / BINARY_HEAP_BUDGET_DIVISOR)
}

private let BINARY_HEAP_BUDGET_DIVISOR: Int64 = 16

/// Thrown when a book's content exceeds the effective budget; surfaced to the user as a parse error.
public struct BookTooLargeException: Error, LocalizedError, Equatable {
    public let message: String

    public init(message: String) { self.message = message }

    public var errorDescription: String? { message }
}

private let CHUNK_SIZE = 8 * 1024

/// A read that failed: `read` returned a negative count. Java throws an IOException there.
private func readFailure(_ input: InputStream) -> any Error {
    input.streamError ?? CocoaError(.fileReadUnknown)
}

/// Reads up to `n` bytes, looping until `n` is reached or end of stream. A single read may return
/// fewer bytes than requested even when more are available, so it is unreliable for magic-byte
/// detection. Returns exactly what was read (<= n). `input` must already be open.
func readUpTo(_ input: InputStream, _ n: Int) throws -> Data {
    var buf = [UInt8](repeating: 0, count: n)
    var off = 0
    while off < n {
        let r = buf.withUnsafeMutableBufferPointer { input.read($0.baseAddress! + off, maxLength: n - off) }
        if r < 0 { throw readFailure(input) }
        if r == 0 { break }
        off += r
    }
    return Data(buf[0..<off])
}

/// Reads the whole stream, throwing `BookTooLargeException` as soon as `maxBytes` is exceeded.
/// `input` must already be open.
func readAllBounded(_ input: InputStream, maxBytes: Int64) throws -> Data {
    var out = Data()
    var chunk = [UInt8](repeating: 0, count: CHUNK_SIZE)
    var total: Int64 = 0
    while true {
        let r = chunk.withUnsafeMutableBufferPointer { input.read($0.baseAddress!, maxLength: CHUNK_SIZE) }
        if r < 0 { throw readFailure(input) }
        if r == 0 { break }
        total += Int64(r)
        if total > maxBytes { throw BookTooLargeException(message: "Book is too large to open safely.") }
        out.append(contentsOf: chunk[0..<r])
    }
    return out
}

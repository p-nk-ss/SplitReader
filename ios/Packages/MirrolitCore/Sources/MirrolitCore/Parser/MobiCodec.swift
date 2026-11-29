import Foundation

/// What the JVM throws when the MOBI code reads outside its data: `ArrayIndexOutOfBoundsException`
/// (`b[off]`), `StringIndexOutOfBoundsException` (`String(bytes, off, len, cs)`) or the
/// `IllegalArgumentException` of `copyOfRange` / `coerceIn` on an empty range. None of them is caught
/// on the way out of a parse (except around the cover), so each is an ordinary parse failure, and
/// the use case shows its message as Kotlin shows the JVM's.
struct MobiOutOfBounds: Error, LocalizedError, CustomStringConvertible {
    let description: String
    var errorDescription: String? { description }
}

/// Pure byte-level primitives for classic MOBI / PalmDOC, extracted from MobiParser so they can be
/// unit-tested. `u32` returns Int64 to avoid the sign overflow that a 32-bit header field with the
/// high bit set would cause when used as a size/offset.
///
/// A port of `MobiCodec.kt`. Every read is checked against the data and throws `MobiOutOfBounds`
/// where Kotlin's array access throws, so the functions that read are `throws` here. Offsets are from
/// the data's `startIndex` (a `Data` slice keeps its parent's indices).
public enum MobiCodec {

    /// `b[off].toInt() and 0xFF`, or `MobiOutOfBounds` outside `b`.
    static func byte(_ b: Data, _ off: Int) throws -> Int {
        guard off >= 0, off < b.count else {
            throw MobiOutOfBounds(description: "Index \(off) out of bounds for length \(b.count)")
        }
        return Int(b[b.startIndex + off])
    }

    public static func u16(_ b: Data, _ off: Int) throws -> Int {
        (try byte(b, off) << 8) | (try byte(b, off &+ 1))
    }

    public static func u32(_ b: Data, _ off: Int) throws -> Int64 {
        (Int64(try byte(b, off)) << 24) |
            (Int64(try byte(b, off &+ 1)) << 16) |
            (Int64(try byte(b, off &+ 2)) << 8) |
            Int64(try byte(b, off &+ 3))
    }

    /// Size of the trailing data entries appended to a text record, stripped before decompression.
    /// Ported from the MOBI spec / kindleunpack `getSizeOfTrailingDataEntries`.
    ///
    /// `flags` is a u16 from the header; like Kotlin's `shr`, a negative value would never shift to 0.
    /// One entry is < 2^28 and, once the running total passes `size`, the next entries are 0 -- so the
    /// total stays below `size + 2^28` and the plain `Int` sums equal Kotlin's 32-bit ones.
    public static func trailingDataSize(_ data: Data, size: Int, flags: Int) throws -> Int {
        func entrySize(_ end: Int) throws -> Int {
            var bitpos = 0
            var result = 0
            var pos = end
            if pos <= 0 { return 0 }
            while true {
                let v = try byte(data, pos - 1)
                result = result | ((v & 0x7F) << bitpos)
                bitpos += 7
                pos -= 1
                if v & 0x80 != 0 || bitpos >= 28 || pos == 0 { return result }
            }
        }
        var num = 0
        var testFlags = flags >> 1
        while testFlags != 0 {
            if testFlags & 1 == 1 { num += try entrySize(size - num) }
            testFlags = testFlags >> 1
        }
        if flags & 1 == 1 && size - num - 1 >= 0 {
            num += (try byte(data, size - num - 1) & 0x3) + 1
        }
        return num
    }

    /// Text records 1...`lastRecord` (trailing entries stripped, PalmDOC-decompressed when
    /// `compression` is 2, else copied) joined into one byte array. PalmDOC expands text ~5x from the
    /// file, so the file's own size bound does not bound this: the running total is checked against
    /// `maxBytes` (the memory budget, `effectiveMaxDecompressed`) after every record, throwing
    /// `BookTooLargeException` before anything more is kept.
    ///
    /// Kotlin decompresses a whole record before that check; here a record stops decompressing as soon
    /// as it alone passes the rest of the budget (PalmDOC output only grows, so the check after it
    /// would throw the same exception) -- one hostile record never holds more than the budget.
    public static func decompressText(
        record: (Int) throws -> Data,
        lastRecord: Int,
        compression: Int,
        extraDataFlags: Int,
        maxBytes: Int64,
        beforeRecord: () throws -> Void = {}
    ) throws -> Data {
        var textBytes = Data()
        var i = 1
        while i <= lastRecord {
            try beforeRecord()
            let data = try record(i)
            var size = data.count - (try trailingDataSize(data, size: data.count, flags: extraDataFlags))
            if size < 0 { size = 0 }
            let remaining = maxBytes - Int64(textBytes.count)
            let chunk: Data?
            switch compression {
            case 2: chunk = try palmDocDecompress(data, length: size, limit: remaining)
            default: chunk = copyOf(data, size) // compression == 1 (none)
            }
            guard let chunk, Int64(textBytes.count) + Int64(chunk.count) <= maxBytes else {
                throw BookTooLargeException(message: "Book is too large to open safely.")
            }
            textBytes.append(chunk)
            i += 1
        }
        return textBytes
    }

    /// Kotlin `data.copyOf(size)`: the first `size` bytes, zero-padded when `size` is past the end.
    private static func copyOf(_ data: Data, _ size: Int) -> Data {
        if size <= data.count { return Data(data.prefix(size)) }
        return Data(data) + Data(count: size - data.count)
    }

    /// PalmDOC (LZ77 variant) decompression. A back-reference with distance 0 is skipped (guard).
    public static func palmDocDecompress(_ input: Data, length: Int) throws -> Data {
        try palmDocDecompress(input, length: length, limit: nil)!
    }

    /// `palmDocDecompress`, or nil as soon as the output is longer than `limit` bytes.
    static func palmDocDecompress(_ input: Data, length: Int, limit: Int64?) throws -> Data? {
        let bytes = [UInt8](input)
        func at(_ i: Int) throws -> Int {
            guard i >= 0, i < bytes.count else {
                throw MobiOutOfBounds(description: "Index \(i) out of bounds for length \(bytes.count)")
            }
            return Int(bytes[i])
        }
        // Kotlin starts with max(64, length * 8) bytes and doubles; the capacity is not observable.
        var out: [UInt8] = []
        out.reserveCapacity(max(64, min(length, bytes.count)))
        var i = 0
        while i < length {
            let c = try at(i)
            i += 1
            switch c {
            case 0x00:
                out.append(0)
            case 0x01...0x08:
                var j = 0
                while j < c && i < length { out.append(UInt8(try at(i))); i += 1; j += 1 }
            case 0x09...0x7F:
                out.append(UInt8(c))
            case 0x80...0xBF:
                if i < length {
                    let c2 = try at(i)
                    i += 1
                    let pair = ((c << 8) | c2) & 0x3FFF
                    let distance = pair >> 3
                    let copyLen = (pair & 0x07) + 3
                    var src = out.count - distance
                    if distance > 0 && src >= 0 {
                        var k = 0
                        while k < copyLen { out.append(out[src]); src += 1; k += 1 }
                    }
                }
            default: // 0xC0...0xFF: space + (c & 0x7F)
                out.append(0x20)
                out.append(UInt8(c ^ 0x80))
            }
            if let limit, Int64(out.count) > limit { return nil }
        }
        return Data(out)
    }
}

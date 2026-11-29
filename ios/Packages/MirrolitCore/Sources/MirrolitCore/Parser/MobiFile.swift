import Foundation

/// Minimal reader for the Palm Database (PDB) container that MOBI/PRC files are built on.
/// Parses the 78-byte header and the record-offset table, exposing each record as a byte slice.
///
/// Layout: 78-byte header, then `recordCount` 8-byte record-info entries (4-byte data offset +
/// 1-byte attributes + 3-byte unique id). Record *i* spans `[offset_i, offset_{i+1})`, the last
/// running to end-of-file.
///
/// A port of `MobiFile.kt`. Kotlin's constructor throws when the offset table runs past the end of
/// the file (`ArrayIndexOutOfBoundsException` from `u32`), so `init` throws here.
public struct MobiFile: Sendable {
    private let bytes: Data

    /// PDB type+creator, e.g. "BOOKMOBI" for MOBI, "TEXtREAd" for plain PalmDOC.
    public let typeCreator: String

    public let recordCount: Int

    /// Kotlin `u32(…).toInt()`: the 32-bit value read as a signed Int (an offset >= 2^31 is negative).
    private let recordOffsets: [Int32]

    public init(_ bytes: Data) throws {
        self.bytes = bytes
        typeCreator = bytes.count >= 68 ? javaUSASCIIString(Data(bytes.dropFirst(60).prefix(8))) : ""
        recordCount = bytes.count >= 78 ? try MobiCodec.u16(bytes, 76) : 0
        var offsets: [Int32] = []
        offsets.reserveCapacity(recordCount)
        for i in 0..<recordCount {
            offsets.append(Int32(truncatingIfNeeded: try MobiCodec.u32(bytes, 78 + i * 8)))
        }
        recordOffsets = offsets
    }

    /// Returns the raw bytes of record `index` (0-based).
    ///
    /// Kotlin: `require(index in 0 until recordCount)`, then
    /// `copyOfRange(start.coerceIn(0, size), end.coerceIn(start, size))` -- which throws when `start`
    /// is past the end (`coerceIn` on an empty range) or when the coerced range is reversed.
    public func record(_ index: Int) throws -> Data {
        guard index >= 0, index < recordCount else {
            throw MobiOutOfBounds(description: "record index \(index) out of range (count=\(recordCount))")
        }
        let size = bytes.count
        let start = Int(recordOffsets[index])
        let end = index + 1 < recordCount ? Int(recordOffsets[index + 1]) : size
        guard start <= size else {
            throw MobiOutOfBounds(description: "Cannot coerce value to an empty range: maximum \(size) is less than minimum \(start).")
        }
        let from = min(max(start, 0), size)
        let to = min(max(end, start), size)
        guard from <= to else {
            throw MobiOutOfBounds(description: "\(from) > \(to)")
        }
        return bytes.subdata(in: (bytes.startIndex + from)..<(bytes.startIndex + to)) // a copy, indexed from 0
    }
}

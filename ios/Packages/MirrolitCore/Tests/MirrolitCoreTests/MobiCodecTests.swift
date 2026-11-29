import Foundation
import Testing
@testable import MirrolitCore

/// A port of `MobiCodecTest.kt`, plus the bounds the Swift port adds (Kotlin throws from the array
/// access; Swift must throw, never trap).
@Suite struct MobiCodecTests {
    private func records(_ list: [Data]) -> (Int) throws -> Data { { list[$0] } }

    @Test("u32_highBitSet_isNonNegativeLong")
    func u32HighBitSet() throws {
        let b = Data([0x80, 0x00, 0x00, 0x01])
        #expect(try MobiCodec.u32(b, 0) == 0x80000001)
        #expect(try MobiCodec.u32(b, 0) > 0)
    }

    @Test("u16_reads_bigEndian")
    func u16BigEndian() throws {
        #expect(try MobiCodec.u16(Data([0x01, 0x02]), 0) == 0x0102)
    }

    @Test("palmDoc_literalRun_roundTrips")
    func palmDocLiteralRun() throws {
        // 0x03 => copy next 3 literal bytes 'A','B','C'
        let input = Data([0x03, 0x41, 0x42, 0x43])
        #expect(try MobiCodec.palmDocDecompress(input, length: input.count) == Data("ABC".utf8))
    }

    @Test("decompressText_joinsRecordsWithinBudget")
    func decompressJoins() throws {
        let list = [Data(), Data("Hello ".utf8), Data("world".utf8)]
        let out = try MobiCodec.decompressText(record: records(list), lastRecord: 2, compression: 1, extraDataFlags: 0, maxBytes: 1000)
        #expect(out == Data("Hello world".utf8))
    }

    @Test("decompressText_overBudget_throws")
    func decompressOverBudget() {
        // PalmDOC text expands ~5x from the file, so the file-size bound alone does not bound it: the
        // decompressed total has the same memory budget as everything else.
        let list = [Data()] + Array(repeating: Data(repeating: 0x61, count: 400), count: 10)
        #expect(throws: BookTooLargeException.self) {
            try MobiCodec.decompressText(record: records(list), lastRecord: 10, compression: 1, extraDataFlags: 0, maxBytes: 3000)
        }
    }

    @Test("palmDoc_distanceZero_doesNotCorruptOrHang")
    func palmDocDistanceZero() throws {
        // A back-reference pair (0x80..0xBF) encoding distance 0 must be skipped, not copied.
        let input = Data([0x41, 0x80, 0x00]) // 'A' then a distance-0 pair
        #expect(try MobiCodec.palmDocDecompress(input, length: input.count) == Data("A".utf8)) // no garbage appended, terminates
    }

    // MARK: - Swift-only

    @Test("a literal run copies its bytes as they are, high bytes included")
    func palmDocLiteralRunOfHighBytes() throws {
        // 0x02 => the next 2 bytes verbatim; read alone, 0xC1 would be " A" (jshell: [-63, -128]).
        #expect(try MobiCodec.palmDocDecompress(Data([0x02, 0xC1, 0x80]), length: 3) == Data([0xC1, 0x80]))
    }

    @Test("a PalmDOC record that alone passes the budget throws while decompressing, at the same total as Kotlin")
    func palmDocRecordOverBudget() throws {
        // 'a', then 100 back-references copying 10 bytes each from distance 1: 1001 bytes out of 201 in.
        let rec = Data([0x61] + Array(repeating: [UInt8(0x80), 0x0F], count: 100).flatMap { $0 })
        let list = [Data(), rec]
        #expect(try MobiCodec.decompressText(record: records(list), lastRecord: 1, compression: 2, extraDataFlags: 0, maxBytes: 1001).count == 1001)
        #expect(throws: BookTooLargeException.self) {
            try MobiCodec.decompressText(record: records(list), lastRecord: 1, compression: 2, extraDataFlags: 0, maxBytes: 1000)
        }
        // It stops as soon as it is over: nothing past the limit is decompressed.
        #expect(try MobiCodec.palmDocDecompress(rec, length: rec.count, limit: 1000) == nil)
        #expect(try MobiCodec.palmDocDecompress(rec, length: rec.count, limit: 1001)?.count == 1001)
    }

    @Test("reads outside the data throw, from a slice's own start too")
    func readsAreBounded() throws {
        #expect(throws: MobiOutOfBounds.self) { try MobiCodec.u16(Data([0x01]), 0) }
        #expect(throws: MobiOutOfBounds.self) { try MobiCodec.u32(Data([1, 2, 3, 4]), 1) }
        #expect(throws: MobiOutOfBounds.self) { try MobiCodec.u16(Data([1, 2]), -1) }
        #expect(throws: MobiOutOfBounds.self) { try MobiCodec.u32(Data([1, 2, 3, 4]), Int.max) }
        let slice = Data([9, 9, 0x01, 0x02]).dropFirst(2)
        #expect(try MobiCodec.u16(slice, 0) == 0x0102)
        // `length` past the input: Kotlin's `input[i]` throws.
        #expect(throws: MobiOutOfBounds.self) { try MobiCodec.palmDocDecompress(Data([0x41]), length: 2) }
        // a `size` past the record: Kotlin's `data[pos - 1]` throws.
        #expect(throws: MobiOutOfBounds.self) { try MobiCodec.trailingDataSize(Data([0x81]), size: 5, flags: 2) }
    }

    @Test("trailing data: a multibyte entry and the multibyte-overlap byte, as kindleunpack")
    func trailingDataSize() throws {
        // bit 1: one trailing entry whose size byte 0x83 (high bit = last byte) says 3; bit 0: the
        // byte before it (0x46) gives (0x46 & 3) + 1 = 3 more.
        let data = Data([0x41, 0x42, 0x43, 0x44, 0x45, 0x46, 0x02, 0x00, 0x83])
        #expect(try MobiCodec.trailingDataSize(data, size: data.count, flags: 0b10) == 3)
        #expect(try MobiCodec.trailingDataSize(data, size: data.count, flags: 0b11) == 6)
        #expect(try MobiCodec.trailingDataSize(data, size: data.count, flags: 0) == 0)
    }
}

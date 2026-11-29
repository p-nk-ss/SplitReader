import Foundation
import Testing
@testable import MirrolitCore

/// One entry of a hand-built zip. `declaredSize` overrides the uncompressed size the headers state
/// (a lying archive); `crc` overrides the checksum; `nameBytes` the raw name (UTF-8 flag never set,
/// as many EPUB writers do).
private struct RawEntry {
    var nameBytes: [UInt8]
    var data: Data
    var deflate = true
    var declaredSize: UInt32?
    var crc: UInt32?

    init(_ name: String, _ data: Data, deflate: Bool = true, declaredSize: UInt32? = nil, crc: UInt32? = nil) {
        self.nameBytes = Array(name.utf8)
        self.data = data
        self.deflate = deflate
        self.declaredSize = declaredSize
        self.crc = crc
    }

    init(nameBytes: [UInt8], _ data: Data) {
        self.nameBytes = nameBytes
        self.data = data
        self.deflate = false
    }
}

private let crcTable: [UInt32] = (0..<256).map { n in
    var c = UInt32(n)
    for _ in 0..<8 { c = (c & 1) != 0 ? (c >> 1) ^ 0xEDB8_8320 : c >> 1 }
    return c
}

private func crc32(_ data: Data) -> UInt32 {
    var crc: UInt32 = 0xFFFF_FFFF
    for byte in data { crc = crcTable[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8) }
    return ~crc
}

/// A minimal zip writer that, unlike ZIPFoundation's or Java's, allows two entries with the same
/// name, lying sizes and wrong checksums -- real-world malformed archives exist. Local headers,
/// data and a central directory: a fully valid archive unless an entry asks otherwise. A Swift
/// port of `ZipReadingTest.rawZipOf`, with DEFLATE added (raw deflate via Foundation's `.zlib`).
private func rawZipOf(_ entries: [RawEntry]) throws -> Data {
    var out = Data()
    func short(_ v: Int) { out.append(UInt8(v & 0xFF)); out.append(UInt8((v >> 8) & 0xFF)) }
    func int(_ v: UInt32) { for shift in stride(from: 0, to: 32, by: 8) { out.append(UInt8((v >> UInt32(shift)) & 0xFF)) } }
    var offsets: [UInt32] = []
    var bodies: [Data] = []
    for e in entries {
        let body = e.deflate ? try (e.data as NSData).compressed(using: .zlib) as Data : e.data
        bodies.append(body)
        offsets.append(UInt32(out.count))
        int(0x0403_4b50)                                       // local file header signature
        short(20); short(0); short(e.deflate ? 8 : 0); short(0); short(0) // version, flags, method, time, date
        int(e.crc ?? crc32(e.data))
        int(UInt32(body.count)); int(e.declaredSize ?? UInt32(e.data.count))
        short(e.nameBytes.count); short(0)
        out.append(contentsOf: e.nameBytes)
        out.append(body)
    }
    let cdStart = out.count
    for (i, e) in entries.enumerated() {
        int(0x0201_4b50)                                       // central directory header signature
        short(20); short(20); short(0); short(e.deflate ? 8 : 0); short(0); short(0)
        int(e.crc ?? crc32(e.data))
        int(UInt32(bodies[i].count)); int(e.declaredSize ?? UInt32(e.data.count))
        short(e.nameBytes.count); short(0); short(0); short(0); short(0)
        int(0)
        int(offsets[i])
        out.append(contentsOf: e.nameBytes)
    }
    let cdEnd = out.count
    int(0x0605_4b50)                                           // end of central directory signature
    short(0); short(0); short(entries.count); short(entries.count)
    int(UInt32(cdEnd - cdStart)); int(UInt32(cdStart)); short(0)
    return out
}

private func zipOf(_ entries: (String, Data)...) throws -> Data { try rawZipOf(entries.map { RawEntry($0.0, $0.1) }) }

private func bytes(_ count: Int, _ value: (Int) -> UInt8) -> Data { Data((0..<count).map(value)) }

private let tooLarge = BookTooLargeException(message: "Book is too large to open safely.")

@Suite struct ZipReadingTests {
    private let fm = FileManager.default

    private func file(_ zip: Data, in dir: URL) throws -> URL {
        let url = dir.appendingPathComponent("book.zip")
        try zip.write(to: url)
        return url
    }

    private func spillDir(_ tmp: URL) -> URL { tmp.appendingPathComponent("spill", isDirectory: true) }

    private func list(_ dir: URL) throws -> [String] { try fm.contentsOfDirectory(atPath: dir.path).sorted() }

    // ── ported from ZipReadingTest ───────────────────────────────────────────────────────────────

    @Test("readsOnlyAcceptedEntries") func readsOnlyAcceptedEntries() throws {
        try withTempDir { (tmp: URL) throws in
            let zip = try zipOf(("a.xhtml", Data("hi".utf8)), ("b.bin", Data([1, 2])))
            let out = try readZipEntries(try file(zip, in: tmp), maxTotal: 1_000) { $0.hasSuffix(".xhtml") }
            #expect(Set(out.keys) == ["a.xhtml"])
            #expect(out["a.xhtml"] == Data("hi".utf8))
            #expect(out["b.bin"] == nil)
        }
    }

    @Test("throwsWhenTotalExceedsLimit") func throwsWhenTotalExceedsLimit() throws {
        try withTempDir { (tmp: URL) throws in
            // Highly compressible 2 MB entry (zip-bomb-like); limit is 1 KB.
            let zip = try zipOf(("big.html", Data(count: 2 * 1024 * 1024)))
            let url = try file(zip, in: tmp)
            #expect(throws: tooLarge) { try readZipEntries(url, maxTotal: 1024) { _ in true } }
        }
    }

    @Test("spilledEntries_manyMediumImagesOverTheMemoryBudget_areStreamedToFiles")
    func spilledEntriesManyMediumImages() throws {
        try withTempDir { (tmp: URL) throws in
            // An illustrated book (Gutenberg's Count of Monte Cristo: 82 MiB of pictures, none over
            // 0.25 MiB) must not be held in memory whole: the pictures go to files, only text is kept.
            let images = (1...10).map { i in ("p\(i).png", bytes(400) { UInt8(truncatingIfNeeded: $0 * i) }) }
            let zip = try rawZipOf([RawEntry("a.xhtml", Data("text".utf8))] + images.map { RawEntry($0.0, $0.1) })
            let out = try readZipEntries(
                try file(zip, in: tmp), memoryBudget: 1000, totalBudget: 1_000_000,
                spillDir: spillDir(tmp), spill: { $0.hasSuffix(".png") }
            ) { _ in true }
            #expect(Set(out.inMemory.keys) == ["a.xhtml"])
            #expect(Set(out.onDisk.keys) == Set(images.map(\.0)))
            for (name, data) in images { #expect(try Data(contentsOf: out.onDisk[name]!) == data) }
        }
    }

    @Test("inMemoryEntry_overTheMemoryBudget_throwsEvenWhenImagesAreSpilled")
    func inMemoryEntryOverTheMemoryBudget() throws {
        try withTempDir { (tmp: URL) throws in
            let zip = try zipOf(("a.xhtml", Data(repeating: 1, count: 2000)))
            let url = try file(zip, in: tmp)
            #expect(throws: tooLarge) {
                try readZipEntries(
                    url, memoryBudget: 1000, totalBudget: 1_000_000,
                    spillDir: spillDir(tmp), spill: { $0.hasSuffix(".png") }
                ) { _ in true }
            }
        }
    }

    @Test("spilledEntries_overTheBookTotal_throw") func spilledEntriesOverTheBookTotal() throws {
        try withTempDir { (tmp: URL) throws in
            // The zip-bomb bound still covers what is written to disk.
            let zip = try rawZipOf((1...10).map { RawEntry("p\($0).png", Data(count: 400)) })
            let url = try file(zip, in: tmp)
            #expect(throws: tooLarge) {
                try readZipEntries(
                    url, memoryBudget: 1_000_000, totalBudget: 3000,
                    spillDir: spillDir(tmp), spill: { $0.hasSuffix(".png") }
                ) { _ in true }
            }
        }
    }

    @Test("spilledEntries_duplicateNames_doNotCollideOnDisk") func spilledEntriesDuplicateNames() throws {
        try withTempDir { (tmp: URL) throws in
            // Two entries share a name (the later one wins, as the in-memory map already does for
            // text); a third, genuinely new entry must still get its own temp file -- not reuse one
            // whose path is still the value a duplicate-named entry points to in the map.
            let first = Data(repeating: 1, count: 10)
            let second = Data(repeating: 2, count: 10) // "dup.png" second occurrence -- this is what should remain
            let third = Data(repeating: 3, count: 10)
            let zip = try rawZipOf([RawEntry("dup.png", first, deflate: false), RawEntry("dup.png", second, deflate: false),
                                    RawEntry("third.png", third, deflate: false)])
            let out = try readZipEntries(
                try file(zip, in: tmp), memoryBudget: 1_000_000, totalBudget: 1_000_000,
                spillDir: spillDir(tmp), spill: { $0.hasSuffix(".png") }
            ) { _ in true }
            #expect(try Data(contentsOf: out.onDisk["dup.png"]!) == second)
            #expect(try Data(contentsOf: out.onDisk["third.png"]!) == third)
        }
    }

    @Test("throwsWhenManyEntriesTogetherExceedLimit") func throwsWhenManyEntriesTogetherExceedLimit() throws {
        try withTempDir { (tmp: URL) throws in
            // Each entry alone is within the limit; combined they are not -- the budget is per book,
            // not per entry, so many medium entries can't add up to an OOM.
            let zip = try zipOf(
                ("a.xhtml", Data(repeating: 1, count: 400)),
                ("b.xhtml", Data(repeating: 2, count: 400)),
                ("c.xhtml", Data(repeating: 3, count: 400))
            )
            let url = try file(zip, in: tmp)
            #expect(throws: tooLarge) { try readZipEntries(url, maxTotal: 1000) { _ in true } }
        }
    }

    // ── hostile archives (Review Focus 4) and ZipInputStream semantics ──────────────────────────

    @Test("a name with ../ is a key as written, and a spilled one is never used as a path")
    func dotDotNameNeverEscapes() throws {
        try withTempDir { (tmp: URL) throws in
            let zip = try zipOf(("../evil.xhtml", Data("text".utf8)), ("../evil.png", Data("pic".utf8)))
            let spill = spillDir(tmp)
            let out = try readZipEntries(
                try file(zip, in: tmp), memoryBudget: 1000, totalBudget: 1000,
                spillDir: spill, spill: { $0.hasSuffix(".png") }
            ) { _ in true }
            #expect(out.inMemory["../evil.xhtml"] == Data("text".utf8))
            #expect(out.onDisk["../evil.png"] == spill.appendingPathComponent("e0"))
            #expect(try Data(contentsOf: out.onDisk["../evil.png"]!) == Data("pic".utf8))
            #expect(try list(tmp) == ["book.zip", "spill"])
            #expect(try list(spill) == ["e0"])
        }
    }

    @Test("a zero-length entry is present with empty data, in memory and spilled")
    func zeroLengthEntry() throws {
        try withTempDir { (tmp: URL) throws in
            let zip = try rawZipOf([RawEntry("z.xhtml", Data()), RawEntry("z.png", Data(), deflate: false)])
            let out = try readZipEntries(
                try file(zip, in: tmp), memoryBudget: 1000, totalBudget: 1000,
                spillDir: spillDir(tmp), spill: { $0.hasSuffix(".png") }
            ) { _ in true }
            #expect(out.inMemory["z.xhtml"] == Data())
            #expect(try Data(contentsOf: #require(out.onDisk["z.png"])) == Data())
        }
    }

    @Test("sizes declared small but content over the budget: the bytes actually read count, nothing escapes the spill dir")
    func declaredSmallButContentOverBudget() throws {
        try withTempDir { (tmp: URL) throws in
            let bomb = Data(count: 2 * 1024 * 1024)
            for spilled in [false, true] {
                let name = spilled ? "big.png" : "big.html"
                let zip = try rawZipOf([RawEntry(name, bomb, declaredSize: 10)])
                let url = try file(zip, in: tmp)
                let spill = spillDir(tmp)
                #expect(throws: tooLarge) {
                    try readZipEntries(url, memoryBudget: 1_000_000, totalBudget: 1024 * 1024,
                                       spillDir: spill, spill: { $0.hasSuffix(".png") }) { _ in true }
                }
                // As Kotlin: the partly written spill file stays in the spill dir (its caller removes
                // the dir); nothing is written anywhere else, and only under a generated name.
                #expect(try list(tmp) == ["book.zip", "spill"])
                #expect(try list(spill) == (spilled ? ["e0"] : []))
                try fm.removeItem(at: spill)
            }
        }
    }

    @Test("sizes declared small but in-memory content over the memory budget: the bytes actually read count")
    func declaredSmallButInMemoryContentOverMemoryBudget() throws {
        try withTempDir { (tmp: URL) throws in
            let zip = try rawZipOf([RawEntry("big.html", Data(count: 64 * 1024), declaredSize: 10)])
            let url = try file(zip, in: tmp)
            #expect(throws: tooLarge) {
                try readZipEntries(url, memoryBudget: 1024, totalBudget: 10 * 1024 * 1024,
                                   spillDir: nil, spill: { _ in false }) { _ in true }
            }
        }
    }

    @Test("an entry whose declared size busts a budget is refused before any of it is read or written")
    func declaredSizeOverBudgetRefusedUpFront() throws {
        try withTempDir { (tmp: URL) throws in
            for spilled in [false, true] {
                let zip = try rawZipOf([RawEntry(spilled ? "big.png" : "big.html", Data(count: 2000))])
                let url = try file(zip, in: tmp)
                let spill = spillDir(tmp)
                var calls = 0
                #expect(throws: tooLarge) {
                    try readZipEntries(url, memoryBudget: spilled ? 1_000_000 : 1000, totalBudget: spilled ? 1000 : 1_000_000,
                                       spillDir: spill, spill: { $0.hasSuffix(".png") },
                                       beforeChunk: { calls += 1 }) { _ in true }
                }
                #expect(calls == 1) // the per-entry call only: not one chunk was read
                #expect(try list(spill) == [])
            }
        }
    }

    @Test("sizes declared small, content larger but within the budget: an invalid entry size, as ZipInputStream")
    func declaredSmallContentLargerWithinBudget() throws {
        try withTempDir { (tmp: URL) throws in
            let zip = try rawZipOf([RawEntry("small.html", Data(count: 100), declaredSize: 10)])
            let url = try file(zip, in: tmp)
            #expect(throws: ZipException(message: "invalid entry size (expected 10 but got 100 bytes)")) {
                try readZipEntries(url, maxTotal: 1000) { _ in true }
            }
        }
    }

    @Test("a wrong checksum fails the read, as ZipInputStream")
    func wrongChecksum() throws {
        try withTempDir { (tmp: URL) throws in
            let data = Data("hello".utf8)
            let zip = try rawZipOf([RawEntry("a.html", data, crc: crc32(data) ^ 1)])
            let url = try file(zip, in: tmp)
            #expect(throws: ZipException.self) { try readZipEntries(url, maxTotal: 1000) { _ in true } }
        }
    }

    @Test("a later in-memory entry with the same name wins")
    func duplicateInMemoryLaterWins() throws {
        try withTempDir { (tmp: URL) throws in
            let zip = try zipOf(("a.html", Data("first".utf8)), ("a.html", Data("second".utf8)))
            let out = try readZipEntries(try file(zip, in: tmp), maxTotal: 1000) { _ in true }
            #expect(out == ["a.html": Data("second".utf8)])
        }
    }

    @Test("directory entries are skipped, even when accepted")
    func directoriesSkipped() throws {
        try withTempDir { (tmp: URL) throws in
            let zip = try zipOf(("OEBPS/", Data()), ("OEBPS/a.html", Data("x".utf8)))
            let out = try readZipEntries(try file(zip, in: tmp), maxTotal: 1000) { _ in true }
            #expect(Array(out.keys) == ["OEBPS/a.html"])
        }
    }

    @Test("a file that is not a zip reads as no entries, as ZipInputStream")
    func notAZip() throws {
        try withTempDir { (tmp: URL) throws in
            for content in [Data("not a zip at all, just text".utf8), Data()] {
                let out = try readZipEntries(try file(content, in: tmp), maxTotal: 1000) { _ in true }
                #expect(out.isEmpty)
            }
        }
    }

    @Test("names are UTF-8 whatever the flag says; a name that is not UTF-8 fails the read, as ZipInputStream")
    func namesAreUTF8() throws {
        try withTempDir { (tmp: URL) throws in
            let ok = try rawZipOf([RawEntry(nameBytes: Array("café.html".utf8), Data("x".utf8))])
            let out = try readZipEntries(try file(ok, in: tmp), maxTotal: 1000) { _ in true }
            #expect(out.keys.map { Array($0.unicodeScalars) } == [Array("café.html".unicodeScalars)])

            let bad = try rawZipOf([RawEntry(nameBytes: [0x63, 0x61, 0x66, 0xE9], Data("x".utf8))])
            let url = try file(bad, in: tmp)
            #expect(throws: ZipException.self) { try readZipEntries(url, maxTotal: 1000) { _ in true } }
        }
    }

    @Test("beforeChunk runs before entries and chunks; what it throws ends the read")
    func beforeChunkEndsTheRead() throws {
        try withTempDir { (tmp: URL) throws in
            let zip = try zipOf(("a.png", Data(count: 100_000)), ("b.png", Data(count: 10)))
            let url = try file(zip, in: tmp)
            var calls = 0
            _ = try readZipEntries(url, memoryBudget: 1_000_000, totalBudget: 1_000_000, spillDir: spillDir(tmp),
                                   spill: { _ in true }, beforeChunk: { calls += 1 }) { _ in true }
            #expect(calls > 2 + 100_000 / (8 * 1024))
            #expect(throws: CancellationError.self) {
                try readZipEntries(url, memoryBudget: 1_000_000, totalBudget: 1_000_000, spillDir: spillDir(tmp),
                                   spill: { _ in true }, beforeChunk: { throw CancellationError() }) { _ in true }
            }
        }
    }
}

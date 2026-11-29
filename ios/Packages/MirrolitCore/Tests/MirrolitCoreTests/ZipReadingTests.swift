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
    /// A zip64 extra field in the central directory declaring this uncompressed size (the 32-bit
    /// field then holds 0xFFFFFFFF).
    var zip64Size: UInt64?
    /// General-purpose flag bit 0 in the central directory.
    var encrypted = false
    /// The local header offset the central directory states, instead of the real one.
    var localHeaderOffset: UInt32?
    /// `ZipOutputStream`'s layout: flag bit 3, zeros for CRC and sizes in the local header, the real
    /// values in a data descriptor after the data and in the central directory.
    var dataDescriptor = false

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
        short(20); short(e.dataDescriptor ? 8 : 0); short(e.deflate ? 8 : 0); short(0); short(0) // version, flags, method, time, date
        if e.dataDescriptor {
            int(0); int(0); int(0)
        } else {
            int(e.crc ?? crc32(e.data))
            int(UInt32(body.count)); int(e.declaredSize ?? UInt32(e.data.count))
        }
        short(e.nameBytes.count); short(0)
        out.append(contentsOf: e.nameBytes)
        out.append(body)
        if e.dataDescriptor {
            int(0x0807_4b50)                                   // data descriptor signature
            int(e.crc ?? crc32(e.data)); int(UInt32(body.count)); int(e.declaredSize ?? UInt32(e.data.count))
        }
    }
    let cdStart = out.count
    for (i, e) in entries.enumerated() {
        int(0x0201_4b50)                                       // central directory header signature
        let flags = (e.encrypted ? 1 : 0) | (e.dataDescriptor ? 8 : 0)
        short(20); short(20); short(flags); short(e.deflate ? 8 : 0); short(0); short(0)
        int(e.crc ?? crc32(e.data))
        int(UInt32(bodies[i].count)); int(e.zip64Size != nil ? 0xFFFF_FFFF : e.declaredSize ?? UInt32(e.data.count))
        short(e.nameBytes.count); short(e.zip64Size != nil ? 12 : 0); short(0); short(0); short(0)
        int(0)
        int(e.localHeaderOffset ?? offsets[i])
        out.append(contentsOf: e.nameBytes)
        if let size = e.zip64Size {                            // zip64 extended information extra field
            short(0x0001); short(8)
            int(UInt32(size & 0xFFFF_FFFF)); int(UInt32(size >> 32))
        }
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

    @Test("a spill file that cannot be created keeps the errno as the underlying error")
    func spillFileNotCreatedKeepsErrno() throws {
        try withTempDir { (tmp: URL) throws in
            let zip = try zipOf(("p.png", Data([1, 2, 3])))
            let url = try file(zip, in: tmp)
            let spill = spillDir(tmp)
            try fm.createDirectory(at: spill, withIntermediateDirectories: true)
            try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: spill.path) // no write: open(2) fails, EACCES
            defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: spill.path) }
            let error = #expect(throws: CocoaError.self) {
                try readZipEntries(url, memoryBudget: 1000, totalBudget: 1000, spillDir: spill, spill: { $0.hasSuffix(".png") }) { _ in true }
            }
            #expect(error?.code == .fileWriteUnknown)
            let underlying = error?.userInfo[NSUnderlyingErrorKey] as? NSError
            #expect(underlying?.domain == NSPOSIXErrorDomain)
            #expect(underlying?.code == Int(EACCES))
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

    // ── review fix round 1 ───────────────────────────────────────────────────────────────────────

    @Test("a zip64 size near UInt64.max after another entry is too large, never an overflow trap")
    func zip64SizeNearMaxIsTooLarge() throws {
        try withTempDir { (tmp: URL) throws in
            var huge = RawEntry("b.html", Data("x".utf8), deflate: false)
            huge.zip64Size = UInt64.max - 5
            let zip = try rawZipOf([RawEntry("a.html", Data("1".utf8), deflate: false), huge])
            let url = try file(zip, in: tmp)
            for spilled in [false, true] {
                #expect(throws: tooLarge) {
                    try readZipEntries(url, memoryBudget: 1_000_000, totalBudget: 1_000_000, spillDir: spillDir(tmp),
                                       spill: { _ in spilled }) { _ in true }
                }
            }
        }
    }

    @Test("an encrypted entry fails the read instead of silently ending it")
    func encryptedEntryFailsTheRead() throws {
        try withTempDir { (tmp: URL) throws in
            var locked = RawEntry("b.html", Data("b".utf8))
            locked.encrypted = true
            let zip = try rawZipOf([RawEntry("a.html", Data("a".utf8)), locked, RawEntry("c.html", Data("c".utf8))])
            let url = try file(zip, in: tmp)
            #expect(throws: ZipException(message: "invalid zip: 1 of 3 entries could be read")) {
                try readZipEntries(url, maxTotal: 1000) { _ in true }
            }
        }
    }

    @Test("a central-directory record whose local header is out of range fails the read")
    func localHeaderOutOfRangeFailsTheRead() throws {
        try withTempDir { (tmp: URL) throws in
            var lost = RawEntry("b.html", Data("b".utf8))
            lost.localHeaderOffset = 0x7FFF_0000
            let zip = try rawZipOf([RawEntry("a.html", Data("a".utf8)), lost, RawEntry("c.html", Data("c".utf8))])
            let url = try file(zip, in: tmp)
            #expect(throws: ZipException(message: "invalid zip: 1 of 3 entries could be read")) {
                try readZipEntries(url, maxTotal: 1000) { _ in true }
            }
        }
    }

    @Test("zip order: each name at its first occurrence, with the value of its last, in memory and on disk")
    func zipOrderIsKept() throws {
        try withTempDir { (tmp: URL) throws in
            let zip = try rawZipOf([
                RawEntry("c.html", Data("c".utf8)), RawEntry("b.png", Data("b1".utf8)), RawEntry("a.html", Data("a1".utf8)),
                RawEntry("z.png", Data("z".utf8)), RawEntry("c.html", Data("c2".utf8)), RawEntry("b.png", Data("b2".utf8)),
                RawEntry("m.html", Data("m".utf8)), RawEntry("a.png", Data("a".utf8)),
            ])
            let out = try readZipEntries(
                try file(zip, in: tmp), memoryBudget: 1000, totalBudget: 1000,
                spillDir: spillDir(tmp), spill: { $0.hasSuffix(".png") }
            ) { _ in true }
            #expect(out.inMemoryOrder == ["c.html", "a.html", "m.html"])
            #expect(out.onDiskOrder == ["b.png", "z.png", "a.png"])
            #expect(out.inMemory["c.html"] == Data("c2".utf8))
            #expect(try Data(contentsOf: out.onDisk["b.png"]!) == Data("b2".utf8))
            #expect(Set(out.inMemory.keys) == Set(out.inMemoryOrder))
            #expect(Set(out.onDisk.keys) == Set(out.onDiskOrder))
        }
    }

    /// Kotlin's LinkedHashMap keys are exact; a Swift String key would merge the NFC and NFD spellings.
    @Test("two names that differ only by normalization are two entries, each with its value and position")
    func normalizationVariantsAreTwoEntries() throws {
        try withTempDir { (tmp: URL) throws in
            let nfc = "caf\u{E9}", nfd = "cafe\u{301}"
            let zip = try rawZipOf([
                RawEntry("\(nfc).html", Data("composed".utf8)), RawEntry("\(nfd).png", Data("p-decomposed".utf8)),
                RawEntry("\(nfd).html", Data("decomposed".utf8)), RawEntry("\(nfc).png", Data("p-composed".utf8)),
            ])
            let out = try readZipEntries(
                try file(zip, in: tmp), memoryBudget: 1000, totalBudget: 1000,
                spillDir: spillDir(tmp), spill: { $0.hasSuffix(".png") }
            ) { _ in true }
            #expect(scalarsEqual(out.inMemoryOrder, ["\(nfc).html", "\(nfd).html"]))
            #expect(scalarsEqual(out.onDiskOrder, ["\(nfd).png", "\(nfc).png"]))
            #expect(out.inMemory["\(nfc).html"] == Data("composed".utf8))
            #expect(out.inMemory["\(nfd).html"] == Data("decomposed".utf8))
            #expect(try Data(contentsOf: #require(out.onDisk["\(nfd).png"])) == Data("p-decomposed".utf8))
            #expect(try Data(contentsOf: #require(out.onDisk["\(nfc).png"])) == Data("p-composed".utf8))

            let plain = try readZipEntries(try file(zip, in: tmp), maxTotal: 1000) { _ in true }
            #expect(plain.count == 4)
            #expect(plain["\(nfd).html"] == Data("decomposed".utf8))
        }
    }

    @Test("ZipOutputStream's layout (flag bit 3, sizes only in the data descriptor) reads, in memory and spilled")
    func dataDescriptorLayoutReads() throws {
        try withTempDir { (tmp: URL) throws in
            let text = Data("<html>chapter</html>".utf8)
            let picture = bytes(30_000) { UInt8(truncatingIfNeeded: $0 * 7) }
            var a = RawEntry("a.xhtml", text)
            a.dataDescriptor = true
            var p = RawEntry("p.png", picture)
            p.dataDescriptor = true
            let zip = try rawZipOf([a, p])
            let out = try readZipEntries(
                try file(zip, in: tmp), memoryBudget: 1000, totalBudget: 100_000,
                spillDir: spillDir(tmp), spill: { $0.hasSuffix(".png") }
            ) { _ in true }
            #expect(out.inMemory["a.xhtml"] == text)
            #expect(try Data(contentsOf: #require(out.onDisk["p.png"])) == picture)
            #expect(out.inMemoryOrder == ["a.xhtml"])
            #expect(out.onDiskOrder == ["p.png"])
        }
    }
}

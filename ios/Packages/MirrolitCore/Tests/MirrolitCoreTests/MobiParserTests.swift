import Foundation
import Testing
@testable import MirrolitCore
import MirrolitCoreTestSupport

/// Swift-only `MobiParser` cases no Kotlin test file covers: the failure messages of the fixtures,
/// truncated files, hostile headers and a fuzz run. Every expected outcome is what the Kotlin code
/// does with the same bytes, run in jshell against the app's classes (PARITY.md §7).
@Suite struct MobiParserTests {
    private let fm = FileManager.default

    private enum Outcome: Equatable, CustomStringConvertible {
        case opens(title: String, author: String, cover: String?, chapters: [[String]])
        case fails(String)

        var description: String {
            switch self {
            case let .opens(t, a, c, ch): "opens(\(t.unicodeScalars.map { String($0.value, radix: 16) }), \(a), \(c ?? "nil"), \(ch))"
            case let .fails(m): "fails(\(m))"
            }
        }

        /// Exact: titles and paragraphs compared scalar by scalar.
        func matches(_ other: Outcome) -> Bool {
            switch (self, other) {
            case let (.opens(t1, a1, c1, ch1), .opens(t2, a2, c2, ch2)):
                return scalarsEqual(t1, t2) && scalarsEqual(a1, a2) && c1 == c2 && ch1.count == ch2.count
                    && zip(ch1, ch2).allSatisfy { scalarsEqual($0, $1) }
            case let (.fails(m1), .fails(m2)): return m1 == m2
            default: return false
            }
        }
    }

    /// Kotlin's `IndexOutOfBounds…` / `IllegalArgumentException` from a read outside the data.
    private static let outOfBounds = "out of bounds"

    private func files(_ env: ParserEnvironment) -> [String] {
        ["covers", "images"].flatMap { d in (try? fm.contentsOfDirectory(atPath: env.filesDir.appendingPathComponent(d).path)) ?? [] }
    }

    /// Parses `bytes` as a `.mobi` file; a failed parse must leave nothing in `filesDir`.
    private func outcome(_ bytes: Data, _ dir: URL, parser: MobiParser = MobiParser()) async throws -> Outcome {
        let env = try EpubFixtures.environment(dir.appendingPathComponent(UUID().uuidString))
        let file = dir.appendingPathComponent("\(UUID().uuidString).mobi")
        try bytes.write(to: file)
        do {
            let book = try await parser.parse(EpubFixtures.source(file), in: env)
            #expect(!files(env).contains { $0.kotlinContains(".part-") }, "no temp file left: \(files(env))")
            return .opens(
                title: book.title, author: book.author, cover: book.coverPath.map { ($0 as NSString).pathExtension },
                chapters: book.chapters.map { [$0.title] + $0.paragraphs }
            )
        } catch let e as IllegalStateException {
            #expect(files(env) == [], "nothing left in filesDir after \(e.message)")
            return .fails(e.message)
        } catch is MobiOutOfBounds {
            #expect(files(env) == [])
            return .fails(Self.outOfBounds)
        }
    }

    @Test("the fixtures that fail on Android fail with its messages")
    func fixtureFailures() async throws {
        try await withTempDir { dir in
            let expected: [(String, Outcome)] = [
                ("drm.mobi", .fails("This MOBI is DRM-protected and can't be opened.")),
                ("huffcdic.mobi", .fails("This MOBI uses HUFF/CDIC compression, which isn't supported yet.")),
                ("kf8.azw3", .fails("This looks like an AZW3/KF8 file, which isn't supported yet.")),
                ("corrupt.mobi", .fails(Self.outOfBounds)), // the record table runs past the 78 bytes
            ]
            for (name, want) in expected {
                let got = try await outcome(Data(contentsOf: fixture(name)), dir)
                #expect(got.matches(want), "\(name): \(got)")
            }
        }
    }

    @Test("MobiFile: a record table past the end throws; record() follows Kotlin's coerceIn / copyOfRange")
    func mobiFileRecords() throws {
        func pdb(_ offsets: [Int], total: Int) -> Data {
            var b = [UInt8](repeating: 0, count: 78)
            b.replaceSubrange(60..<68, with: Array("BOOKMOBI".utf8))
            b.replaceSubrange(76..<78, with: MobiBuilder.u16(offsets.count))
            for (i, o) in offsets.enumerated() { b += MobiBuilder.u32(o) + MobiBuilder.u32(i) }
            return Data(b + [UInt8](repeating: 0x41, count: max(0, total - b.count)))
        }
        var short = [UInt8](repeating: 0, count: 78)
        short[77] = 1 // one record, no table
        #expect(throws: MobiOutOfBounds.self) { try MobiFile(Data(short)) }
        short += [0, 0, 0] // 3 of the 4 offset bytes
        #expect(throws: MobiOutOfBounds.self) { try MobiFile(Data(short)) }
        #expect(try MobiFile(Data(short + [0])).recordCount == 1) // the offset is enough (attributes/id not read)
        #expect(try MobiFile(Data(count: 77)).recordCount == 0)

        let f = try MobiFile(pdb([120, 130, 125, 0x7FFF_FFF0, -5], total: 140))
        #expect(scalarsEqual(f.typeCreator, "BOOKMOBI"))
        #expect(try f.record(0) == Data(repeating: 0x41, count: 10))
        #expect(try f.record(1) == Data()) // end before start: coerced up to start
        #expect(try f.record(2) == Data(repeating: 0x41, count: 15)) // to 0x7FFFFFF0, coerced down to the end
        #expect(throws: MobiOutOfBounds.self) { try f.record(3) } // start past the end: coerceIn on an empty range
        #expect(try f.record(4).count == 140) // negative start: from 0 to the end
        #expect(throws: MobiOutOfBounds.self) { try f.record(5) }
        #expect(throws: MobiOutOfBounds.self) { try f.record(-1) }
        // negative start and a negative end: copyOfRange(0, -3) throws
        #expect(throws: MobiOutOfBounds.self) { try MobiFile(pdb([-5, -3], total: 100)).record(0) }
    }

    @Test("kf8.azw3 is routed to MobiParser by its BOOKMOBI magic, as on Android")
    func canParse() {
        let p = MobiParser()
        var header = Data(count: 68)
        header.replaceSubrange(60..<68, with: Data("BOOKMOBI".utf8))
        #expect(p.canParse(fileName: "kf8.azw3", mimeType: "", header: header))
        header.replaceSubrange(60..<68, with: Data("TEXtREAd".utf8))
        #expect(p.canParse(fileName: "x.bin", mimeType: "", header: header))
        #expect(p.canParse(fileName: "x.bin", mimeType: "", header: header.dropFirst(0))) // a slice
        header.replaceSubrange(60..<68, with: Data("BOOKMOBX".utf8))
        #expect(!p.canParse(fileName: "kf8.azw3", mimeType: "", header: header))
        #expect(!p.canParse(fileName: "kf8.azw3", mimeType: "", header: Data("BOOKMOBI".utf8)))
        #expect(p.canParse(fileName: "BOOK.PRC", mimeType: "", header: Data()))
        #expect(p.canParse(fileName: "book.Azw", mimeType: "", header: Data()))
        #expect(p.canParse(fileName: "book", mimeType: "application/x-MOBIpocket-ebook", header: Data()))
        #expect(!p.canParse(fileName: "book.azw3", mimeType: "", header: Data()))
    }

    @Test("plain.mobi cut short: no records, a broken record table, or the text up to the cut -- never a crash")
    func truncatedPlain() async throws {
        try await withTempDir { dir in
            let full = try Data(contentsOf: fixture("plain.mobi"))
            #expect(full.count == 388)
            let opening = "There are no headings and no page breaks anywhere in this short book,"
            let expected: [(Int, Outcome)] = [
                (0, .fails("Invalid MOBI: no records")),
                (60, .fails("Invalid MOBI: no records")),
                (78, .fails(Self.outOfBounds)),
                // Android opens the text as far as it goes (jshell): the cut falls inside the one text record.
                (200, .opens(title: "Plain MOBI Test", author: "Unknown", cover: nil, chapters: [["Chapter 1", opening + " which"]])),
                (full.count / 2, .opens(title: "Plain MOBI Test", author: "Unknown", cover: nil, chapters: [["Chapter 1", opening]])),
            ]
            for (cut, want) in expected {
                let got = try await outcome(full.prefix(cut), dir)
                #expect(got.matches(want), "cut at \(cut): \(got)")
            }
        }
    }

    @Test("hostile and edge-case headers end as on Android")
    func edgeCases() async throws {
        let hello = ["One", "Hello there, a paragraph with enough words."]
        func opens(_ title: String = "Builder Test", author: String = "Unknown", cover: String? = nil, chapters: [[String]]? = nil) -> Outcome {
            .opens(title: title, author: author, cover: cover, chapters: chapters ?? [hello])
        }
        let expected: [String: Outcome] = [
            "plain": opens(),
            "cover": opens(cover: "jpg"),
            "cover png": opens(cover: "png"),
            "cover gif": opens(cover: "gif"),
            "cover unknown is jpg": opens(cover: "jpg"),
            // record() throws inside extractCover: caught, the cover is lost. The text record then runs on
            // over the picture's bytes, which are bare text after the last </p>.
            "cover record past the end": opens(chapters: [hello + ["\u{FFFD}\u{FFFD}\u{FFFD}cover"]]),
            "cover offset negative": opens(cover: "jpg"), // firstImageIndex - 1: the text record is the "cover"
            "cover offset wraps": opens(),
            "empty cover record": opens(cover: "jpg"),
            "exth start wraps negative": .fails(Self.outOfBounds), // 16 + 0x7FFFFFF8 wraps; String(rec0, start, 4) throws
            "exth start negative": .fails(Self.outOfBounds),
            // Kotlin: `p + len` wraps, passes the check, and `copyOfRange` computes a ~2 GB length and runs
            // out of memory (OutOfMemoryError, which ParseBookUseCase does not catch). Swift throws.
            "exth length wraps": .fails(Self.outOfBounds),
            "exth length short": opens(), // a record it cannot read stops every later one
            "exth count huge": opens("Title"),
            "exth count negative": opens(),
            "exth texts cp1252 and trimmed": opens("Caf\u{E9}\u{FFFD}\u{20AC}", author: "Au\u{0}thor"),
            "exth 201 long data": opens(cover: "jpg"), // beInt keeps the low 32 bits: 0x01_0000_0000 -> 0
            "exth flag off": opens(),
            "full name": opens("Nom \u{E9}t\u{1F600}"),
            "full name cp1252": opens("\u{201C}A\u{201D}\u{FFFD}"),
            "full name blank": opens(),
            "full name wraps": .fails(Self.outOfBounds), // off + len wraps; String(rec0, off, len) throws
            "full name past the end": opens(),
            "pdb name with high bytes": opens("A\u{FFFD}\u{FFFD}B"),
            "pdb name blank": opens("Unknown"),
            "cp1252 text": opens(chapters: [["Chapter 1", "Caf\u{E9} \u{20AC}\u{FFFD}\u{FFFD}\u{FFFD}\u{FFFD}\u{FFFD}\u{178} text here."]]),
            "unknown code page is cp1252": opens(chapters: [["Chapter 1", "\u{C0}\u{E9}"]]),
            "invalid utf8": opens(chapters: [["Chapter 1", "a\u{FFFD}A\u{FFFD}\u{FFFD}\u{FFFD}\u{FFFD}\u{FFFD}\u{FFFD}\u{FFFD}b"]]),
            "palmdoc with trailing entries": opens(chapters: [["Title", "Hello hello hello world, Hello hello again."]]),
            "palmdoc two records": opens(chapters: [["Chapter 1", "First record text, continued in the second."]]),
            "version 8": .fails("This looks like an AZW3/KF8 file, which isn't supported yet."),
            "version negative": opens(),
            "drm": .fails("This MOBI is DRM-protected and can't be opened."),
            "huff": .fails("This MOBI uses HUFF/CDIC compression, which isn't supported yet."),
            "no text": .fails("No readable text found in MOBI file"),
            "text record past the end": .fails(Self.outOfBounds),
            "record 0 negative offset": opens(),
            "record 0 reversed": .fails(Self.outOfBounds),
        ]
        try await withTempDir { dir in
            let cases = MobiEdgeCases.all
            #expect(cases.count == expected.count)
            for (name, bytes) in cases {
                let want = try #require(expected[name], "no expectation for \(name)")
                let got = try await outcome(bytes, dir)
                #expect(got.matches(want), "\(name): \(got)")
            }
        }
    }

    @Test("a cover that cannot be read is one lost picture, reported once")
    func lostCoverIsReported() async throws {
        try await withTempDir { dir in
            let crashes = FakeCrashReporter()
            let bytes = try #require(MobiEdgeCases.all.first { $0.name == "cover record past the end" }).bytes
            let got = try await outcome(bytes, dir, parser: MobiParser(crashReporter: crashes))
            #expect(got.matches(.opens(title: "Builder Test", author: "Unknown", cover: nil, chapters: [["One", "Hello there, a paragraph with enough words.", "\u{FFFD}\u{FFFD}\u{FFFD}cover"]])))
            #expect(crashes.calls.map(\.message) == ["1 picture of a MOBI book could not be saved"])
            #expect(crashes.calls.first?.error is MobiOutOfBounds)
        }
    }

    @Test("the decompressed text is bounded by the memory budget")
    func textBudget() async throws {
        try await withTempDir { dir in
            var b = MobiBuilder()
            b.compression = 2
            // 4007 bytes of text from ~0.8 KB of PalmDOC (back-references of 10 bytes each).
            let html = Array(("<p>" + String(repeating: "word ", count: 800) + "</p>").utf8)
            b.text = [palmDocCompress(html)]
            #expect(b.text[0].count < 1000)
            let file = dir.appendingPathComponent("big.mobi")
            try b.build().write(to: file)
            // effectiveMaxDecompressed = memoryLimit / 4: the ~1.2 KB file is read, the 4 KB of text is not.
            let env = try EpubFixtures.environment(dir, memoryLimit: 4 * 4000)
            await #expect(throws: BookTooLargeException(message: "Book is too large to open safely.")) {
                try await MobiParser().parse(EpubFixtures.source(file), in: env)
            }
            let roomy = try EpubFixtures.environment(dir.appendingPathComponent("roomy"), memoryLimit: 4 * 5000)
            let book = try await MobiParser().parse(EpubFixtures.source(file), in: roomy)
            #expect(book.chapters.first?.paragraphs.first?.utf16Length == 800 * 5 - 1)
        }
    }

    /// SplitMix64, fixed seed: the same cases on every run.
    private struct Rng {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func below(_ n: Int) -> Int { n <= 0 ? 0 : Int(next() % UInt64(n)) }
    }

    /// Fuzz seeds: the repo fixtures (few cases each: six have no MOBI header, four fail at the first
    /// checks) and builder books that take every header path -- EXTH 100/503/201, full name, cover,
    /// PalmDOC, extra-data flags with trailing entries on every text record -- with most of the cases.
    /// `everyHeader`: a builder book with EXTH 100/503/201/103, full name and cover, which
    /// `fuzzSeedsOpen` pins whole.
    static var fuzzSeeds: [(name: String, bytes: [UInt8], cases: Int, everyHeader: Bool)] {
        let u32 = MobiBuilder.u32
        let fixtures = ["classic-h2.mobi", "corrupt.mobi", "drm.mobi", "h1-h2.mobi", "huffcdic.mobi", "kf8.azw3",
                        "pagebreaks-and-h2.mobi", "pagebreaks.mobi", "palmdoc-distance0.mobi", "plain.mobi"]
        var seeds = fixtures.map { ($0, [UInt8]((try? Data(contentsOf: fixture($0))) ?? Data()), 60, false) }
        func book(_ name: String, everyHeader: Bool = true, _ change: (inout MobiBuilder) -> Void) {
            var b = MobiBuilder()
            b.exth = [(100, Array("An Author".utf8)), (503, Array("The Title".utf8)), (201, u32(0)),
                      (103, Array("A description of the book, long enough to be its synopsis.".utf8))]
            b.fullName = Array("Full Name".utf8)
            b.images = [MobiEdgeCases.jpeg]
            change(&b)
            seeds.append((name, [UInt8](b.build()), 900, everyHeader))
        }
        // The record boundary falls inside a paragraph: trailing bytes left in (or too many cut) show in its text.
        let one = Array("<h1>One</h1><p>The first chapter, with a paragraph".utf8)
        let two = Array(" of enough words.</p><mbp:pagebreak/><h2>Two</h2><p>The second chapter, with another paragraph of words.</p>".utf8)
        book("cover", everyHeader: false) { b in
            b.exth = [(201, u32(0))]
            b.fullName = []
            b.text = [Array("<h1>One</h1><p>Hello there, a paragraph with enough words.</p>".utf8)]
        }
        // PalmDOC, flags 0b11: each record ends with its multibyte byte (low 2 bits + 1 bytes) and one entry of 3.
        book("palmdoc 0b11") { b in
            b.compression = 2
            b.extraDataFlags = 0b11
            b.text = [palmDocCompress(one) + [0x00, 0x41, 0x42, 0x83], palmDocCompress(two) + [0x7F, 0x01, 0x41, 0x42, 0x83]]
        }
        // Uncompressed, flags 0b110: two trailing entries of 2 bytes on each record.
        book("plain 0b110") { b in
            b.extraDataFlags = 0b110
            b.text = [one + [0x41, 0x82, 0x42, 0x82], two + [0x43, 0x82, 0x44, 0x82]]
        }
        // Flags 0xFFFF: 15 one-byte entries (0x81) and the multibyte byte before them.
        book("flags 0xFFFF") { b in
            b.extraDataFlags = 0xFFFF
            let tail: [UInt8] = [0x00] + [UInt8](repeating: 0x81, count: 15)
            b.text = [one + tail, two + tail]
        }
        return seeds
    }

    /// The stage a damaged file reaches, recomputed with MobiFile / MobiCodec the way `parse` gets there
    /// (statistics only: what the fuzz exercises).
    private enum Stage: Int { case container, header, decompression, chapters }
    private func stage(_ bytes: [UInt8]) -> Stage {
        guard let pdb = try? MobiFile(Data(bytes)), pdb.recordCount >= 1, let rec0 = try? pdb.record(0) else { return .container }
        guard let compression = try? MobiCodec.u16(rec0, 0), let count = try? MobiCodec.u16(rec0, 8),
              (try? MobiCodec.u16(rec0, 12)) == 0, compression != 17480 else { return .header }
        let has = rec0.count >= 20 && rec0.subdata(in: 16..<20) == Data("MOBI".utf8)
        var flags = 0
        if has {
            guard let length = try? MobiCodec.u32(rec0, 20) else { return .header }
            let l = Int32(truncatingIfNeeded: length)
            if rec0.count >= 40 {
                guard let version = try? MobiCodec.u32(rec0, 36), Int32(truncatingIfNeeded: version) < 8 else { return .header }
            }
            guard (try? MobiCodec.u32(rec0, 28)) != nil else { return .header }
            if l >= 0x70 { guard (try? MobiCodec.u32(rec0, 108)) != nil else { return .header } }
            if l >= 0xE4 {
                guard let f = try? MobiCodec.u16(rec0, 0xF2) else { return .header }
                flags = f
            }
            guard (try? MobiCodec.u32(rec0, 0x80)) != nil else { return .header }
        }
        let text = try? MobiCodec.decompressText(record: pdb.record, lastRecord: min(count, pdb.recordCount - 1),
                                                 compression: compression, extraDataFlags: flags, maxBytes: MAX_DECOMPRESSED)
        return text == nil ? .decompression : .chapters
    }

    /// Where `fuzz` writes the case it is about to run (overwritten before each case, before any
    /// production code touches its bytes): after a Swift trap kills the test process, this file names
    /// the case that trapped. It is `$TMPDIR/mirrolit-mobi-fuzz-last-case-<pid>.txt` -- one per test
    /// process, so concurrent runs (two worktrees) never share it; after a crash take the newest,
    /// `ls -t "$TMPDIR"/mirrolit-mobi-fuzz-last-case-*.txt | head -1`. A run that returns or throws
    /// removes its own; only a crashed run leaves one. To replay that case alone, run
    /// `MOBI_FUZZ_CASE='<seed>#<iteration>' swift test --package-path ios/Packages/MirrolitCore --filter MobiParserTests/fuzz`
    /// (every variant is still generated in order, so the RNG reaches the same bytes; only that one is
    /// run, and the test fails unless exactly one case matched).
    static let fuzzLastCaseFile = FileManager.default.temporaryDirectory
        .appendingPathComponent("mirrolit-mobi-fuzz-last-case-\(ProcessInfo.processInfo.processIdentifier).txt")

    @Test("fuzz: fixtures and header-complete books, damaged by flips, cuts and hostile 32-bit values, return or throw a parse error")
    func fuzz() async throws {
        var rng = Rng(state: 6)
        let only = ProcessInfo.processInfo.environment["MOBI_FUZZ_CASE"]
        let hostile: [Int] = [0, 1, 0x7FFF_FFFF, 0x8000_0000, 0xFFFF_FFFF]
        var opened = 0, failed = 0, total = 0
        var reached = [Stage: Int]()
        defer { try? FileManager.default.removeItem(at: Self.fuzzLastCaseFile) } // returned or thrown, not crashed
        try await withTempDir { dir in
            let env = try EpubFixtures.environment(dir)
            for seed in Self.fuzzSeeds {
                let original = seed.bytes
                try #require(!original.isEmpty, "seed \(seed.name)")
                // Header region: PDB header, record table and record 0 (up to record 1's start).
                let rec1 = original.count >= 90 ? Int(try MobiCodec.u32(Data(original), 86)) : original.count
                let headerEnd = min(original.count, max(78, rec1))
                for k in 0..<seed.cases {
                    var m = original
                    switch k % 10 {
                    case 0: // a cut
                        m = Array(m.prefix(rng.below(m.count + 1)))
                    case 1, 2, 3, 4: // hostile 32-bit (or 16-bit) values in the header region
                        for _ in 0...rng.below(2) {
                            let pos = rng.below(headerEnd)
                            let values = hostile + [m.count - 1, m.count, m.count + 1]
                            let v = MobiBuilder.u32(values[rng.below(values.count)])
                            let bytes = rng.below(3) == 0 ? Array(v.suffix(2)) : v
                            for (i, b) in bytes.enumerated() where pos + i < m.count { m[pos + i] = b }
                        }
                    case 5, 6: // flips in the text and image records only
                        for _ in 0...rng.below(8) where headerEnd < m.count {
                            let pos = headerEnd + rng.below(m.count - headerEnd)
                            m[pos] = UInt8(truncatingIfNeeded: rng.next())
                        }
                    default: // flips anywhere, some also cut
                        for _ in 0...rng.below(8) where !m.isEmpty {
                            let pos = rng.below(m.count)
                            m[pos] = rng.below(4) == 0 ? m[pos] ^ UInt8(1 << rng.below(8)) : UInt8(truncatingIfNeeded: rng.next())
                        }
                        if rng.below(5) == 0 { m = Array(m.prefix(rng.below(m.count + 1))) }
                    }
                    let caseName = "\(seed.name)#\(k)"
                    if let only, only != caseName { continue }
                    // First, before `stage` or `parse` runs production code on the bytes.
                    try? Data(caseName.utf8).write(to: Self.fuzzLastCaseFile)
                    total += 1
                    reached[stage(m), default: 0] += 1
                    let file = dir.appendingPathComponent("f.mobi")
                    try Data(m).write(to: file)
                    do {
                        _ = try await MobiParser().parse(EpubFixtures.source(file), in: env)
                        opened += 1
                    } catch is IllegalStateException, is MobiOutOfBounds, is BookTooLargeException {
                        failed += 1
                    } catch {
                        Issue.record("\(caseName): unexpected \(type(of: error)): \(error)")
                    }
                    #expect(!files(env).contains { $0.kotlinContains(".part-") }, "\(caseName): a temp file was left: \(files(env))")
                }
            }
        }
        if let only {
            #expect(total == 1, "MOBI_FUZZ_CASE=\(only) matched \(total) cases (expected exactly one)")
            return
        }
        // The seed is fixed, so these are exact. After an intended change to the seeds, the mutations or
        // the parser, rerun, take the new values from the failure message, and say why in the commit.
        // They also depend on SwiftSoup (the chapters' HTML) and the OS Unicode tables (text that
        // reaches a chapter): expect a re-pin after a SwiftSoup bump or a macOS update, and check
        // that only the counts moved (no trap, no new kind of error).
        let stages: [Int] = (0...3).map { reached[Stage(rawValue: $0)!, default: 0] }
        #expect(total == 4200)
        let counts: [Int] = [opened, failed]
        #expect(counts == [3179, 1021], "opened, failed")
        #expect(stages == [299, 455, 169, 3277], "stopped in container / header / decompression; reached chapter building")
    }

    @Test("the fuzz's builder books open whole: every header path is taken before they are damaged")
    func fuzzSeedsOpen() async throws {
        try await withTempDir { dir in
            let books = Self.fuzzSeeds.filter(\.everyHeader)
            try #require(books.map(\.name) == ["palmdoc 0b11", "plain 0b110", "flags 0xFFFF"])
            for seed in books {
                let got = try await outcome(Data(seed.bytes), dir)
                let want = Outcome.opens(title: "The Title", author: "An Author", cover: "jpg", chapters: [
                    ["One", "The first chapter, with a paragraph of enough words."],
                    ["Two", "The second chapter, with another paragraph of words."],
                ])
                #expect(got.matches(want), "\(seed.name): \(got)")
            }
        }
    }
}

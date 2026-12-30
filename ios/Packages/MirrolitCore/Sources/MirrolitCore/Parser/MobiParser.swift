import Foundation

/// Parser for classic MOBI / PalmDOC e-books (MOBI 6, `.mobi`/`.prc`).
///
/// Reads the PDB container (`MobiFile`), decodes the PalmDOC + MOBI + EXTH headers in record 0,
/// decompresses the text records (uncompressed or PalmDOC), then reuses `HtmlChapterExtractor`
/// on the resulting HTML — so chapter/epigraph handling matches EPUB.
///
/// Out of scope (clear errors, no crash): HUFF/CDIC compression and AZW3/KF8 (a separate format),
/// and DRM-protected files. These can be added later as additional `BookParser`s.
///
/// A port of `MobiParser.kt`, function by function in the Kotlin order. Header fields Kotlin reads
/// with `u32(…).toInt()` are Kotlin `Int`s: `Int32` here, and the offset sums Kotlin makes on them
/// (`16 + mobiHeaderLength`, `start + 12`, `p + len`, `off + len`, `firstImageIndex + coverOffset`)
/// wrap as Kotlin's do (`&+`), so a hostile header takes the same path -- a wrapped sum that passes
/// a bounds check then fails the read that follows, as on the JVM. Kotlin's test seams `tempNameFor`
/// / `afterPictures` are immutable here (a parser is `Sendable`) and set by the internal initializer.
final class MobiParser: BookParser {

    private let crashReporter: any CrashReporter

    let supportedExtensions = ["mobi", "prc", "azw"]
    let priority = 10

    /// Test seam: name of the temp file the cover is staged in next to its final file.
    let tempNameFor: @Sendable (URL) -> String

    /// Test seam: runs once the cover is written, just before the parse succeeds.
    let afterPictures: @Sendable () async throws -> Void

    /// Built by hand (tests): nothing is reported unless a reporter is given.
    convenience init(crashReporter: any CrashReporter = NoCrashReporter()) {
        self.init(crashReporter: crashReporter, tempNameFor: StagedFiles.defaultTempName, afterPictures: {})
    }

    init(
        crashReporter: any CrashReporter = NoCrashReporter(),
        tempNameFor: @escaping @Sendable (URL) -> String = StagedFiles.defaultTempName,
        afterPictures: @escaping @Sendable () async throws -> Void = {}
    ) {
        self.crashReporter = crashReporter
        self.tempNameFor = tempNameFor
        self.afterPictures = afterPictures
    }

    func canParse(fileName: String, mimeType: String, header: Data) -> Bool {
        supportedExtensions.contains { fileName.kotlinHasSuffixIgnoringCase(".\($0)") } ||
            mimeType.kotlinContainsIgnoringCase("mobi") ||
            // PDB type+creator at offset 60: "BOOKMOBI" (MOBI) or "TEXtREAd" (plain PalmDOC).
            (header.count >= 68 && {
                let it = javaUSASCIIString(Data(header.dropFirst(60).prefix(8)))
                return scalarsEqual(it, "BOOKMOBI") || scalarsEqual(it, "TEXtREAd")
            }())
    }

    func parse(_ source: BookSource, in env: ParserEnvironment) async throws -> Book {
        StagedFiles.sweepStale(filesDir: env.filesDir)
        // MOBIs are re-parsed on every open and the cover's path is deterministic per book key --
        // an owned book's cover IS that file. It is written to a temp file and moved into place only
        // once the whole parse has succeeded; a failed or cancelled parse (CancellationError
        // included -- rethrown) only removes its own temp.
        let staged = StagedFiles(tempNameFor: tempNameFor)
        do {
            let book = try await parse(source, env, staged)
            try Task.checkCancellation()
            let committed = staged.commit(book)
            staged.reportLost(crashReporter, book: "a MOBI")
            return committed
        } catch {
            staged.rollback()
            throw error
        }
    }

    private func parse(_ source: BookSource, _ env: ParserEnvironment, _ staged: StagedFiles) async throws -> Book {
        // Kotlin reads the ContentResolver stream ("Cannot open file" when there is none); here the
        // book is a file URL, and a file that cannot be read throws from the read.
        guard let input = InputStream(url: source.file) else { throw IllegalStateException(message: "Cannot open file") }
        input.open()
        defer { input.close() }
        let memoryBudget = effectiveMaxDecompressed(maxMemory: env.memoryLimit)
        let bytes = try readAllBounded(input, maxBytes: memoryBudget)

        let pdb = try MobiFile(bytes)
        if pdb.recordCount < 1 { throw IllegalStateException(message: "Invalid MOBI: no records") }
        let rec0 = try pdb.record(0)

        // ── PalmDOC header (first 16 bytes of record 0) ──
        let compression = try MobiCodec.u16(rec0, 0)          // 1 = none, 2 = PalmDOC, 17480 = HUFF/CDIC
        let textRecordCount = try MobiCodec.u16(rec0, 8)
        let encryption = try MobiCodec.u16(rec0, 12)
        if encryption != 0 { throw IllegalStateException(message: "This MOBI is DRM-protected and can't be opened.") }
        if compression == 17480 {
            throw IllegalStateException(message: "This MOBI uses HUFF/CDIC compression, which isn't supported yet.")
        }

        // ── MOBI header (starts at offset 16 of record 0), if present ──
        let hasMobiHeader = rec0.count >= 20 && rec0.subdata(in: 16..<20) == Data("MOBI".utf8)
        let mobiHeaderLength: Int32 = hasMobiHeader ? try int(MobiCodec.u32(rec0, 20)) : 0
        // File version at 0x24: 8 = KF8/AZW3, which we don't parse yet. A combo MOBI6+KF8 file keeps
        // a v6 header in record 0, so it falls through here and is read as plain MOBI6.
        let fileVersion: Int32 = hasMobiHeader && rec0.count >= 40 ? try int(MobiCodec.u32(rec0, 36)) : 6
        if fileVersion >= 8 {
            throw IllegalStateException(message: "This looks like an AZW3/KF8 file, which isn't supported yet.")
        }
        let textEncoding: Int32 = hasMobiHeader ? try int(MobiCodec.u32(rec0, 28)) : 1252
        let charset: Charset = textEncoding == 65001 ? .utf8 : .cp1252
        let firstImageIndex: Int32 = hasMobiHeader && mobiHeaderLength >= 0x70 ? try int(MobiCodec.u32(rec0, 108)) : -1
        // "Extra data flags" mark trailing bytes appended to each text record (must be stripped).
        let extraDataFlags = hasMobiHeader && mobiHeaderLength >= 0xE4 ? try MobiCodec.u16(rec0, 0xF2) : 0

        let exth: [Int32: String] = if try hasMobiHeader && (MobiCodec.u32(rec0, 0x80) & 0x40) != 0 {
            try parseExth(rec0, 16 &+ mobiHeaderLength)
        } else { [:] }

        // ── Decompress the text records into one HTML blob ──
        let lastTextRecord = min(textRecordCount, pdb.recordCount - 1)
        let textBytes = try MobiCodec.decompressText(
            record: pdb.record,
            lastRecord: lastTextRecord,
            compression: compression,
            extraDataFlags: extraDataFlags,
            maxBytes: memoryBudget,
            beforeRecord: { try Task.checkCancellation() }
        )
        let html = charset.decode(textBytes)

        // ── Metadata ──
        let fullName = hasMobiHeader ? try readFullName(rec0, charset) : nil
        let title = exth[503] ?? fullName ?? pdbDisplayName(bytes) ?? "Unknown"
        let author = exth[100] ?? "Unknown"

        // ── Chapters: split on MOBI page breaks, then reuse the shared HTML extractor ──
        let chapters = try buildChapters(html, MarkupBudget(limit: memoryBudget, trees: env.treeLimit, held: Int64(textBytes.count)))
        if chapters.isEmpty { throw IllegalStateException(message: "No readable text found in MOBI file") }

        let coverPath = extractCover(pdb, exth, firstImageIndex, source.key, env, staged)
        try await afterPictures()

        let synopsis = SynopsisExtractor.build(description: exth[103], paragraphs: chapters.flatMap(\.paragraphs), maxWeight: min(memoryBudget, env.treeLimit))

        return Book(title: title, author: author, chapters: chapters, filePath: source.key, coverPath: coverPath, synopsis: synopsis)
    }

    // ── Chapter building ─────────────────────────────────────────────────────

    // Inline illustrations are intentionally not supported for classic MOBI: the decompressed
    // PalmDOC text stream has no surviving <img> anchors (image records are addressed by index via
    // EXTH), so there is nothing to anchor into the chapter flow. Only the cover is extracted.
    private func buildChapters(_ html: String, _ budget: MarkupBudget) throws -> [Chapter] {
        try budget.beforeSplit(html)
        let fragments = MobiChapterSplitter.split(html)

        var chapters: [Chapter] = []
        for fragment in fragments {
            // Swift only (final review M4): Kotlin has no ensureActive() here; output is unchanged.
            try Task.checkCancellation()
            try budget.beforeTree(fragment)
            let result = try HtmlChapterExtractor.parse(fragment, budget: budget)
            try budget.keep(result.itemCount)
            if result.isEmpty { continue }

            if !result.preHeadingParagraphs.isEmpty {
                chapters.append(Chapter(
                    index: chapters.count,
                    title: "Chapter \(chapters.count + 1)",
                    paragraphs: result.preHeadingParagraphs
                ))
            }
            let allParagraphs = result.epigraphParagraphs + result.mainParagraphs
            if result.headingTitle != nil || !allParagraphs.isEmpty {
                chapters.append(Chapter(
                    index: chapters.count,
                    title: result.headingTitle ?? "Chapter \(chapters.count + 1)",
                    paragraphs: allParagraphs,
                    epigraphCount: result.epigraphParagraphs.count
                ))
            }
        }
        return chapters
    }

    // ── EXTH metadata ────────────────────────────────────────────────────────

    /// Parses the EXTH header at `start` in record 0, returning the record-type → string map.
    ///
    /// Kotlin's `repeat(count)` skips a record it cannot read (`return@repeat`) without moving `p`, so
    /// every later turn skips the same way: here the loop stops there instead of spinning up to 2^31 times.
    private func parseExth(_ rec0: Data, _ start: Int32) throws -> [Int32: String] {
        let size = rec0.count
        if Int(start &+ 12) > size { return [:] }
        // `String(rec0, start, 4, US_ASCII)`: throws for a (wrapped) negative start.
        guard start >= 0, Int(start) + 4 <= size else {
            throw MobiOutOfBounds(description: "offset \(start), count 4, length \(size)")
        }
        if !scalarsEqual(javaUSASCIIString(rec0.subdata(in: Int(start)..<(Int(start) + 4))), "EXTH") { return [:] }
        let count = try int(MobiCodec.u32(rec0, Int(start &+ 8)))
        var out: [Int32: String] = [:]
        var p = start &+ 12
        var turn: Int32 = 0
        while turn < count {
            turn += 1
            if Int(p &+ 8) > size { break }
            let type = try int(MobiCodec.u32(rec0, Int(p)))
            let len = try int(MobiCodec.u32(rec0, Int(p &+ 4)))
            if len < 8 || Int(p &+ len) > size { break }
            // `copyOfRange(p + 8, p + len)`: a wrapped `p + len` is below `p + 8` and throws.
            let from = Int(p &+ 8), to = Int(p &+ len)
            guard from >= 0, from <= to else { throw MobiOutOfBounds(description: "\(from) > \(to)") }
            let data = rec0.subdata(in: from..<to)
            switch type {
            case 100, 103, 503: out[type] = javaDecodeWindows1252(data).kotlinTrim() // author, description, updated title
            case 201: out[type] = String(beInt(data))                                 // cover record offset
            default: break
            }
            p = p &+ len
        }
        return out
    }

    // ── Cover extraction ─────────────────────────────────────────────────────

    private func extractCover(
        _ pdb: MobiFile,
        _ exth: [Int32: String],
        _ firstImageIndex: Int32,
        _ filePath: String,
        _ env: ParserEnvironment,
        _ staged: StagedFiles
    ) -> String? {
        guard let coverOffset = exth[201].flatMap({ Int32($0) }) else { return nil }
        if firstImageIndex < 0 { return nil }
        let recIndex = firstImageIndex &+ coverOffset
        if !(0..<Int32(pdb.recordCount)).contains(recIndex) { return nil }
        do {
            let img = try pdb.record(Int(recIndex))
            let b = [UInt8](img.prefix(2))
            let ext = if img.count >= 3 && b[0] == 0xFF && b[1] == 0xD8 {
                "jpg"
            } else if img.count >= 4 && b[0] == 0x89 && b[1] == UInt8(ascii: "P") {
                "png"
            } else if img.count >= 3 && b[0] == UInt8(ascii: "G") && b[1] == UInt8(ascii: "I") {
                "gif"
            } else {
                "jpg"
            }
            let coversDir = env.filesDir.appendingPathComponent("covers", isDirectory: true)
            try? FileManager.default.createDirectory(at: coversDir, withIntermediateDirectories: true) // Kotlin mkdirs()
            let hash = stableId(filePath)
            let coverFile = coversDir.appendingPathComponent("\(hash).\(ext)")
            return staged.stage(coverFile, write: { try img.write(to: $0) }) ? coverFile.path : nil
        } catch {
            staged.noteLost(error)
            return nil
        }
    }

    // ── Helpers ──────────────────────────────────────────────────────────────

    private func readFullName(_ rec0: Data, _ charset: Charset) throws -> String? {
        let off = try int(MobiCodec.u32(rec0, 0x54))
        let len = try int(MobiCodec.u32(rec0, 0x58))
        if off <= 0 || len <= 0 || Int(off &+ len) > rec0.count { return nil }
        // `String(rec0, off, len, charset)` checks the range itself: a wrapped `off + len` throws there.
        guard Int(off) + Int(len) <= rec0.count else {
            throw MobiOutOfBounds(description: "offset \(off), count \(len), length \(rec0.count)")
        }
        let name = charset.decode(rec0.subdata(in: Int(off)..<(Int(off) + Int(len)))).kotlinTrim()
        return name.kotlinIsBlank ? nil : name
    }

    private func pdbDisplayName(_ bytes: Data) -> String? {
        if bytes.count < 32 { return nil }
        let head = [UInt8](bytes.prefix(32))
        let end = head.firstIndex(of: 0) ?? 32
        let name = javaUSASCIIString(Data(head[0..<end])).kotlinTrim()
        return name.kotlinIsBlank ? nil : name
    }

    /// Kotlin `v = (v shl 8) or (b and 0xFF)` over every byte, in a 32-bit Int.
    private func beInt(_ data: Data) -> Int32 {
        var v: Int32 = 0
        for b in data { v = (v &<< 8) | Int32(b) }
        return v
    }

    /// Kotlin `Long.toInt()`: the low 32 bits, signed.
    private func int(_ v: Int64) -> Int32 { Int32(truncatingIfNeeded: v) }

    /// The two charsets Kotlin decodes MOBI text with (`Charsets.UTF_8` / `CP1252`), by Java's decoders.
    private enum Charset {
        case utf8, cp1252

        func decode(_ data: Data) -> String {
            switch self {
            case .utf8: javaDecodeUTF8(data)
            case .cp1252: javaDecodeWindows1252(data)
            }
        }
    }
}

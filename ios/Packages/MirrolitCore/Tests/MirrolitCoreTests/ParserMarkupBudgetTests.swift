import Foundation
import Testing
@testable import MirrolitCore

/// A port of `ParserMarkupBudgetTest.kt`: a few KB of a hostile EPUB or MOBI unpack to a text inside the
/// budget whose tree is not. Such a book is refused before the tree is built, and a real book as large as
/// the largest known one is not.
// One at a time: these compute without a pause.
@Suite(.serialized) struct ParserMarkupBudgetTests {
    private static let mb = 1024 * 1024
    private let mb = ParserMarkupBudgetTests.mb
    private let smallHeap = Int64(16 * ParserMarkupBudgetTests.mb) // budget 4 MB

    private func x(_ s: String, _ n: Int) -> String { String(repeating: s, count: n) }

    private func epub(_ dir: URL, _ chapters: [String], manifestExtra: String = "", extra: [(String, Data)] = [], metadata: String = "") throws -> URL {
        try TestEpub.write(
            dir, chapters.enumerated().map { ("OEBPS/c\($0.offset).xhtml", Data(TestEpub.html($0.element).utf8)) } + extra,
            manifest: chapters.indices.map { TestEpub.doc("c\($0)", "c\($0).xhtml") }.joined() + manifestExtra,
            spine: chapters.indices.map { "c\($0)" }, metadata: metadata
        )
    }

    private func parse(_ file: URL, _ dir: URL, _ heap: Int64) async throws -> Book {
        let parser: any BookParser = file.pathExtension == "mobi" ? MobiParser() : EpubParser()
        return try await parser.parse(EpubFixtures.source(file), in: EpubFixtures.environment(dir, memoryLimit: heap))
    }

    private func open(_ heap: Int64, _ make: (URL) throws -> URL) async throws -> Book {
        try await withTempDir { dir in try await parse(try make(dir), dir, heap) }
    }

    /// The file is far smaller than what it is refused for: 4 MB of text, 8 MB with a tree.
    private func expectRefused(maxFileBytes: Int = 40 * 1024, heap: Int64? = nil, _ line: Int = #line, _ make: (URL) throws -> URL) async throws {
        try await withTempDir { dir in
            let file = try make(dir)
            let size = try Data(contentsOf: file).count
            #expect(size <= maxFileBytes, "line \(line): the file is \(size) bytes, not a small one")
            do {
                _ = try await parse(file, dir, heap ?? smallHeap)
                Issue.record("line \(line): it opened")
            } catch {
                #expect(error as? BookTooLargeException == BookTooLargeException(message: "Book is too large to open safely."), "line \(line): \(error)")
            }
        }
    }

    // ── EPUB ──

    @Test("a small epub of nothing but tags is refused")
    func tagsOnly() async throws {
        try await expectRefused { try epub($0, ["<h1>T</h1>" + x("<p>a</p>", 2 * mb / 8)]) }
        try await expectRefused { try epub($0, ["<h1>T</h1>" + x("a<p>", 2 * mb / 4)]) }
        // One paragraph is all it leaves: only the tree is large.
        try await expectRefused { try epub($0, ["<h1>T</h1><p>x" + x("a<br>", 2 * mb / 5)]) }
    }

    @Test("a small epub of nothing but attributes is refused")
    func attributesOnly() async throws {
        try await expectRefused { try epub($0, ["<h1>T</h1><p>x</p>" + x("<p" + x(" a b c d", 100) + ">", 2 * mb / 804)]) }
    }

    @Test("tags spread over many small chapters are refused too")
    func manyChapters() async throws {
        // Each tree is a small part of the budget; the paragraphs they leave behind are not.
        try await expectRefused(maxFileBytes: 60 * 1024) { try epub($0, Array(repeating: "<h1>T</h1>" + x("<p>a", 2_000), count: 100)) }
    }

    @Test("pictures spread over many chapters count like paragraphs")
    func manyPictures() async throws {
        let chapters = Array(repeating: "<h1>T</h1><p>x</p>" + x(#"<img src="p.png"/>"#, 1_000), count: 100)
        try await expectRefused(maxFileBytes: 60 * 1024) { try epub($0, chapters, extra: [("OEBPS/p.png", TestEpub.picture("P"))]) }
    }

    @Test("the book's own xml files of nothing but tags are refused")
    func ownXmlFiles() async throws {
        try await expectRefused { try epub($0, ["<h1>T</h1><p>Text.</p>"], manifestExtra: x("<item/>", 100_000)) }
        for name in ["META-INF/encryption.xml", "META-INF/container.xml"] {
            try await expectRefused { try epub($0, ["<h1>T</h1><p>Text.</p>"], extra: [(name, Data(x("<a/>", 100_000).utf8))]) }
        }
    }

    @Test("an epub of the same size in ordinary paragraphs opens")
    func ordinaryEpub() async throws {
        let paragraph = "<p>" + x("word ", 200) + "</p>"
        let count = 2 * mb / paragraph.utf8.count
        let book = try await open(smallHeap) { try epub($0, ["<h1>T</h1>" + x(paragraph, count)]) }
        #expect(book.chapters.map(\.paragraphs.count) == [count])
    }

    /// The Greek Iliad (Gutenberg 36248), the corpus book with the most markup: one file of 1.8 MB, 72,939 `<`.
    @Test("a book marked up like the largest real one opens wherever its text does")
    func largestRealBook() async throws {
        let row = "<tr><td class=\"line\">" + x("\u{3BC}\u{3AE}\u{3BD}\u{3B9}\u{3BD} ", 4) + "</td><td><a id=\"l\"></a>5</td></tr>\n"
        for heap in [64, 96, 128, 256] {
            let book = try await open(Int64(heap * mb)) { try epub($0, ["<h1>T</h1><table>" + x(row, 73_000 / 8) + "</table>"]) }
            #expect(book.chapters.map(\.paragraphs.count) == [73_000 / 8])
        }
    }

    // ── iOS only: the limit of a tree ──

    private func parse(_ file: URL, _ dir: URL, deviceGB: UInt64) async throws -> Book {
        let environment = ParserEnvironment(
            filesDir: dir.appendingPathComponent("files"), cacheDir: dir.appendingPathComponent("cache"),
            memoryLimit: ParserEnvironment.defaultMemoryLimit(physicalMemory: deviceGB << 30),
            treeLimit: ParserEnvironment.defaultTreeLimit(physicalMemory: deviceGB << 30)
        )
        let parser: any BookParser = file.pathExtension == "mobi" ? MobiParser() : EpubParser()
        return try await parser.parse(EpubFixtures.source(file), in: environment)
    }

    @Test("a page of nothing but elements with many attributes is refused before its tree is built", arguments: [3, 6] as [UInt64])
    func hostileTree(deviceGB: UInt64) async throws {
        let unit = "<br" + "abcdefghijklmnopqrstuvwxyz".map { " \($0)" }.joined() + ">"
        let weight = MarkupBudget.markupWeight(unit.utf8)
        let most = Int64(deviceGB << 30) / 32
        // 4 or 8 MB of text.
        let hostile = "<h1>T</h1><p>x</p>" + x(unit, Int(most / weight) + 1)
        try await withTempDir { dir in
            let tooLarge = BookTooLargeException(message: "Book is too large to open safely.")
            let file = try epub(dir, [hostile])
            await #expect(throws: tooLarge) { try await parse(file, dir, deviceGB: deviceGB) }
            let mobiFile = try mobi(dir, hostile, times: 1)
            await #expect(throws: tooLarge) { try await parse(mobiFile, dir, deviceGB: deviceGB) }
        }
    }

    @Test("a large ordinary book opens on a device of 3 GB")
    func largeOrdinaryBook() async throws {
        let row = "<tr><td class=\"line\">" + x("\u{3BC}\u{3AE}\u{3BD}\u{3B9}\u{3BD} ", 4) + "</td><td><a id=\"l\"></a>5</td></tr>\n"
        // Twice the markup of the largest real book in one file, and as much text as four long novels.
        let table = "<h1>T</h1><table>" + x(row, 2 * 73_000 / 8) + "</table>"
        let chapter = "<h1>T</h1>" + x("<p>" + x("word ", 200) + "</p>", 200)
        try await withTempDir { dir in
            let book = try await parse(try epub(dir, [table] + Array(repeating: chapter, count: 40)), dir, deviceGB: 3)
            #expect(book.chapters.map(\.paragraphs.count) == [2 * 73_000 / 8] + Array(repeating: 200, count: 40))
        }
    }

    @Test("tables whose anchors close themselves, or are never closed, open on a device of 3 GB")
    func anchorsInTables() async throws {
        // SwiftSoup's trees of these are hardly larger than the source; only an estimate can go wrong.
        let anchors = (0..<400).map { "<tr><td><a id=\"r\($0)\"/>Text \($0)</td><td>text</td></tr>" }.joined()
        let index = (0..<150).map { "<tr><td><a href=\"c\($0).html\">Title \($0)<td>\($0)" }.joined()
        for (table, paragraphs) in [(anchors, 500), (index, 2_000)] {
            await #expect(throws: Never.self, "\(table.prefix(40))") {
                try await withTempDir { dir in
                    let file = try epub(dir, ["<h1>T</h1><table>\(table)</table>" + x("<p>Text.</p>", paragraphs)])
                    let book = try await parse(file, dir, deviceGB: 3)
                    try #require(book.chapters.count == 1)
                    #expect(book.chapters[0].paragraphs.suffix(paragraphs) == ArraySlice(Array(repeating: "Text.", count: paragraphs)))
                }
            }
        }
    }

    @Test("a dictionary of 30,000 entries in one file opens on a device of 3 GB")
    func dictionary() async throws {
        let entries = (0..<30_000).map { "<dt id=\"w\($0)\"><b>word \($0)</b></dt>\n<dd class=\"entry\">What <i>word \($0)</i> means, and how it is used.</dd>\n" }.joined()
        try await withTempDir { dir in
            let book = try await parse(try epub(dir, ["<h1>A</h1><dl>\(entries)</dl>"]), dir, deviceGB: 3)
            #expect(book.chapters.map(\.paragraphs.count) == [60_000])
        }
    }

    // ── The synopsis: escaped markup holds no `<` until it is decoded ──

    @Test("escaped markup in the description or the first paragraph is not all built into a tree")
    func escapedMarkup() async throws {
        // Its tree would be over the budget, so it is given up; the book opens all the same.
        let escaped = x("&lt;br&gt;", 100_000)
        let described = try await open(smallHeap) {
            try epub($0, ["<h1>T</h1><p>\(x("Text. ", 10))</p>"], metadata: "<dc:description>\(escaped)Late.</dc:description>")
        }
        #expect(described.synopsis == x("Text. ", 10).kotlinTrim())
        #expect(try await open(smallHeap) { try epub($0, ["<h1>T</h1><p>\(escaped)Late.</p>"]) }.synopsis == nil)
        #expect(try await open(smallHeap) { try mobi($0, "<p>\(escaped)Late.", times: 1) }.synopsis == nil)
    }

    // ── Nested blockquotes: each level reads its paragraphs again ──

    private func quotes(_ levels: Int, _ inside: String) -> String { "<h1>T</h1>" + x("<blockquote>", levels) + inside + x("</blockquote>", levels) }

    @Test("blockquotes nested in hundreds are refused")
    func nestedInHundreds() async throws {
        let heap = Int64(256 * mb)
        let shape = "<h1>T</h1>" + x("<blockquote>", 1500) + x("<p>a", 1500) // 24 KB
        try await expectRefused(heap: heap) { try epub($0, [shape]) }
        try await expectRefused(heap: heap) { try mobi($0, shape, times: 1) }
        // By the extractor itself: not when the paragraphs are there to be counted.
        #expect(throws: BookTooLargeException.self) { try HtmlChapterExtractor.parse(shape, budget: MarkupBudget(limit: heap / 4, held: 0)) }
        // Few items but long texts: in paragraphs, straight in the quote, in paragraphs inside paragraphs.
        let text = x("word ", 20_000)
        try await expectRefused(heap: heap) { try epub($0, [quotes(1500, "<p>\(text)</p>")]) }
        try await expectRefused(heap: heap) { try epub($0, [quotes(1500, text)]) }
        try await expectRefused(maxFileBytes: 100 * 1024, heap: heap) { try mobi($0, quotes(1500, x("word ", 8_000)), times: 1) }
        try await expectRefused(heap: heap) { try epub($0, [quotes(1500, "<p>\u{AD}\u{200B} </p>\(text)")]) } // a paragraph read as blank
        try await expectRefused(heap: heap) { try epub($0, [quotes(1, x("<p><object>", 1500) + text)]) }
    }

    @Test("what the quotes of a chapter repeat counts for the next one")
    func repeatsAddUp() async throws {
        // 2 MB of repeated text a chapter, half the budget, in one paragraph a level.
        try await expectRefused { try epub($0, Array(repeating: quotes(101, "<p>" + x("word ", 2_000) + "</p>"), count: 3)) }
    }

    @Test("quotes in quotes open, their paragraphs read once")
    func quotesInQuotes() async throws {
        let text = x("word ", 200).kotlinTrim()
        let book = try await open(Int64(256 * mb)) { try epub($0, [quotes(4, x("<p>\(text)</p>", 1_000)) + "<p>End.</p>"]) }
        try #require(book.chapters.count == 1)
        #expect(book.chapters[0].paragraphs.count == 1_001)
        #expect(book.chapters[0].epigraphCount == 1_000)
        #expect(book.chapters[0].paragraphs.first == text)
    }

    @Test("a book all in one level of quotes costs no more than any other")
    func oneLevel() async throws {
        let paragraph = "<p>" + x("word ", 200) + "</p>"
        let times = 2 * mb / paragraph.utf8.count // half the budget
        #expect(try await open(smallHeap) { try epub($0, [quotes(1, x(paragraph, times))]) }.chapters.map(\.paragraphs.count) == [times])
    }

    @Test("quotes before the heading or without one are not read by level and do not count")
    func quotesBeforeTheHeading() async throws {
        let nested = x("<blockquote>", 1500) + x("<p>a</p>", 1500) + x("</blockquote>", 1500)
        #expect(try await open(Int64(256 * mb)) { try epub($0, ["\(nested)<h1>T</h1><p>Text.</p>"]) }.chapters.map(\.paragraphs.count) == [1])
        #expect(try await open(Int64(256 * mb)) { try epub($0, [nested]) }.chapters.map(\.paragraphs.count) == [1500])
    }

    // ── MOBI ──

    /// An uncompressed MOBI whose text is `block` `times` times over while the file holds it once: the
    /// record offsets go back and forth between the block's start and its end.
    private func mobi(_ dir: URL, _ block: String, times: Int) throws -> URL {
        let u16 = MobiBuilder.u16, u32 = MobiBuilder.u32
        let text = Array(block.utf8)
        let rec0 = u16(1) + u16(0) + u32(0) + u16(2 * times) + u16(4096) + u32(0)
        let count = 2 * times + 1
        let dataStart = 78 + count * 8 + 2
        let textStart = dataStart + rec0.count
        var out = [UInt8](repeating: 0, count: 78)
        out.replaceSubrange(60..<68, with: Array("BOOKMOBI".utf8))
        out.replaceSubrange(76..<78, with: u16(count))
        out += u32(dataStart) + u32(0)
        for i in 1..<count { out += u32(i % 2 == 1 ? textStart : textStart + text.count) + u32(i) }
        out += u16(0) + rec0 + text
        let f = dir.appendingPathComponent("b\(DispatchTime.now().uptimeNanoseconds).mobi")
        try Data(out).write(to: f)
        return f
    }

    @Test("a small mobi of nothing but tags is refused")
    func mobiTags() async throws {
        try await expectRefused { try mobi($0, x("<p>a</p>", 1250), times: 200) } // 2 MB of text
    }

    @Test("a small mobi of nothing but page breaks is refused")
    func mobiPageBreaks() async throws {
        try await expectRefused { try mobi($0, x("a<mbp:pagebreak>", 1250), times: 100) }
    }

    @Test("a mobi whose pieces fit is refused for the tree of one")
    func mobiOneTree() async throws {
        try await expectRefused { try mobi($0, "<p>x" + x("a<br>", 400), times: 150) } // 60,000 tags: 3.7 MB as pieces, 9.2 MB as a tree
    }

    @Test("what a mobi's chapters leave behind counts for the next one")
    func mobiChaptersAddUp() async throws {
        // 80,000 tags in four chapters: 4.9 MB as pieces, each tree 3.1 MB, each chapter's paragraphs 1.2 MB.
        try await expectRefused(maxFileBytes: 100 * 1024) { try mobi($0, x("<p>a", 20_000) + "<mbp:pagebreak>", times: 4) }
    }

    @Test("a mobi of the same size in ordinary paragraphs opens")
    func ordinaryMobi() async throws {
        let block = x("<p>" + x("word ", 200) + "</p>", 10)
        #expect(try await open(smallHeap) { try mobi($0, block, times: 200) }.chapters.map(\.paragraphs.count) == [2_000])
    }
}

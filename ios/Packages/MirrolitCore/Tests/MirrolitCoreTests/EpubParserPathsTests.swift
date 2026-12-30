import Foundation
import Testing
@testable import MirrolitCore

/// A port of `EpubParserPathsTest.kt`: how an EPUB's own paths (manifest hrefs, picture `src`s, the
/// cover) lead to the files in the archive.
@Suite struct EpubParserPathsTests {
    private func parse(_ file: URL, _ dir: URL) async throws -> Book {
        try await EpubParser().parse(EpubFixtures.source(file), in: EpubFixtures.environment(dir))
    }

    private func html(_ body: String) -> Data { Data(TestEpub.html(body).utf8) }
    private func pictures(_ book: Book) throws -> [[String]] { try book.chapters.map { try $0.images.map { try TestEpub.content($0.path) } } }

    /// The content of the picture shown for `<img src>`, stored in the archive as `entry`; nil = no picture.
    private func shown(_ entry: String, _ src: String) async throws -> String? {
        try await withTempDir { dir in
            let body = #"<h1>One</h1><p>Text.</p><div><img src="\#(src)" alt="a picture"/></div>"#
            let book = try await parse(try TestEpub.write(
                dir, [("OEBPS/c0.xhtml", html(body)), ("OEBPS/\(entry)", TestEpub.picture("RED"))],
                manifest: TestEpub.doc("c0", "c0.xhtml"), spine: ["c0"]
            ), dir)
            try #require(book.chapters.count == 1)
            return try pictures(book)[0].first
        }
    }

    // ── `+` is a plus (form encoding's "+ = space" is not URL path encoding) ──

    @Test("a plus in a picture's src is a plus")
    func plusInSrc() async throws {
        #expect(try await shown("a+b.png", "a+b.png") == "RED")
    }

    @Test("an encoded plus and an encoded space are read as before")
    func encodedPlusAndSpace() async throws {
        #expect(try await shown("a+b.png", "a%2Bb.png") == "RED")
        #expect(try await shown("a b.png", "a%20b.png") == "RED")
    }

    @Test("a src with a malformed escape is taken as it is written")
    func malformedEscape() async throws {
        #expect(try await shown("50%+x.png", "50%+x.png") == "RED")
        #expect(try await shown("a%2.png", "a%2.png") == "RED")
    }

    /// Swift only: Java's decoder replaces bytes that are no UTF-8 (`removingPercentEncoding` gives up),
    /// and compares without case one UTF-16 unit at a time.
    @Test("a src that decodes to no UTF-8 and names that differ in case are matched as Java does")
    func javaDecodingAndCase() async throws {
        #expect(try await shown("a\u{FFFD}b.png", "a%FFb.png") == "RED")
        #expect(try await shown("I.png", "\u{131}.png") == "RED", "a dotless i is an I")
        #expect(try await shown("k.png", "\u{212A}.png") == "RED", "the Kelvin sign is a k")
        #expect(try await shown("SS.png", "\u{DF}.png") == nil)
        #expect(try await shown("caf\u{E9}.png", "cafe\u{301}.png") == nil)
    }

    // ── ...and only when that leads nowhere, the space some tools write a plus for ──

    @Test("a plus written for a space still shows the picture, in any case and by name alone")
    func plusForSpace() async throws {
        #expect(try await shown("a b.png", "a+b.png") == "RED")
        #expect(try await shown("A b.png", "a+B.png") == "RED")
        #expect(try await shown("img/a b.png", "a+b.png") == "RED")
    }

    @Test("the plus goes before the space through every step of the lookup")
    func plusBeforeSpace() async throws {
        try await withTempDir { dir in
            // Found as a plus only by its name in another folder; as a space, exactly where the src says.
            let body = #"<h1>One</h1><p>Text.</p><div><img src="a+b.png" alt="a picture"/></div>"#
            let book = try await parse(try TestEpub.write(
                dir,
                [("OEBPS/c0.xhtml", html(body)), ("OEBPS/a b.png", TestEpub.picture("SPACE")), ("OEBPS/img/a+b.png", TestEpub.picture("PLUS"))],
                manifest: TestEpub.doc("c0", "c0.xhtml"), spine: ["c0"]
            ), dir)
            #expect(try pictures(book) == [["PLUS"]])
        }
    }

    @Test("a plus written for a space in the cover's href, the cover page not repeated")
    func plusForSpaceInCover() async throws {
        try await withTempDir { dir in
            let book = try await parse(try TestEpub.write(
                dir,
                [("OEBPS/cover.xhtml", html(#"<div><img src="a%20b.png" alt="Cover"/></div>"#)),
                 ("OEBPS/c0.xhtml", html("<h1>One</h1><p>Text.</p>")), ("OEBPS/a b.png", TestEpub.picture("RED"))],
                manifest: TestEpub.doc("cv", "cover.xhtml") + TestEpub.doc("c0", "c0.xhtml") +
                    #"<item id="i" href="a+b.png" media-type="image/png" properties="cover-image"/>"#,
                spine: ["cv", "c0"]
            ), dir)
            #expect(try TestEpub.content(try #require(book.coverPath)) == "RED")
            #expect(try pictures(book) == [[]], "the cover is not shown twice")
        }
    }

    /// A book of these pages, whose cover, `cover` in the manifest, is stored as "a+b.png"; page n's file is "p n.xhtml" for `found`.
    private func coverBook(_ pages: String..., cover: String = "a+b.png", found: Bool = false, stored: Bool = true) async throws -> [[String]] {
        try await withTempDir { dir in
            let docs = pages.enumerated().map { n, body in (found ? "OEBPS/p \(n).xhtml" : "OEBPS/p\(n).xhtml", html(body)) }
            return try pictures(try await parse(try TestEpub.write(
                dir,
                docs + [("OEBPS/c.png", TestEpub.picture("BLUE"))] + (stored ? [("OEBPS/a+b.png", TestEpub.picture("RED"))] : []),
                manifest: pages.indices.map { TestEpub.doc("p\($0)", found ? "p%20\($0).xhtml" : "p\($0).xhtml") }.joined() +
                    #"<item id="i" href="\#(cover)" media-type="image/png" properties="cover-image"/>"#,
                spine: pages.indices.map { "p\($0)" }
            ), dir))
        }
    }

    @Test("a book of nothing but its cover, spelled otherwise, keeps the chapter it had")
    func nothingButItsCoverSpelledOtherwise() async throws {
        let page = #"<div><img src="a%2Bb.png" alt=""/></div>"#
        #expect(try await coverBook(page) == [["RED"]])
        // It is the cover all the same: beside anything else it is not repeated.
        #expect(try await coverBook(page, #"<div><img src="c.png" alt=""/></div>"#) == [["BLUE"]])
        #expect(try await coverBook(page, "<h1>One</h1><p>Text.</p>") == [[]])
    }

    @Test("a book of nothing but its cover, spelled alike or not there, had no chapter")
    func nothingButItsCoverSpelledAlike() async throws {
        #expect(try await coverBook(#"<div><img src="a+b.png" alt=""/></div>"#) == [])
        #expect(try await coverBook(#"<div><img src="a%2Bb.png" alt=""/></div>"#, found: true) == [])
        #expect(try await coverBook(#"<div><img src="a%2Bb.png" alt=""/></div>"#, stored: false) == [])
    }

    @Test("a page's picture that reaches the cover's file only through another spelling stays")
    func pictureThatReachesTheCoverOtherwise() async throws {
        let text = "<h1>One</h1><p>Text.</p>"
        for src in ["A+B.PNG", "other/a+b.png"] {
            let page = #"<div><img src="\#(src)" alt=""/></div>"#
            #expect(try await coverBook(page, text) == [["RED"]], "\(src)")
            // A page found only by the resolved href was not there before: it repeats nothing.
            #expect(try await coverBook(page, text, found: true) == [[]], "\(src)")
        }
    }

    @Test("a plus in the cover's href is a plus")
    func plusInCover() async throws {
        try await withTempDir { dir in
            let book = try await parse(try TestEpub.write(
                dir, [("OEBPS/c0.xhtml", html("<h1>One</h1><p>Text.</p>")), ("OEBPS/img/a+b.png", TestEpub.picture("RED"))],
                manifest: TestEpub.doc("c0", "c0.xhtml") + #"<item id="i" href="./img/a+b.png" media-type="image/png" properties="cover-image"/>"#,
                spine: ["c0"]
            ), dir)
            #expect(try TestEpub.content(try #require(book.coverPath, "no cover")) == "RED")
        }
    }

    // ── Spine hrefs ──

    private func chapter(_ title: String, _ extra: String = "") -> Data { html("<h1>\(title)</h1><p>Text of \(title).</p>\(extra)") }

    /// "One" and "Three" stand where their hrefs say; "Two", between them, is stored as `entry` and named by `href`.
    private func titles(_ entry: String, _ href: String, opfPath: String = "OEBPS/content.opf") async throws -> [String] {
        try await withTempDir { dir in
            let folder = opfPath.kotlinSubstringBeforeLast("/")
            return try await parse(try TestEpub.write(
                dir, [("\(folder)/c1.xhtml", chapter("One")), (entry, chapter("Two")), ("\(folder)/c3.xhtml", chapter("Three"))],
                manifest: TestEpub.doc("c1", "c1.xhtml") + TestEpub.doc("c2", href) + TestEpub.doc("c3", "c3.xhtml"),
                spine: ["c1", "c2", "c3"], opfPath: opfPath
            ), dir).chapters.map(\.title)
        }
    }

    private let all = ["One", "Two", "Three"]

    @Test("a spine href written as the entry's name is read")
    func hrefAsWritten() async throws {
        #expect(try await titles("OEBPS/Text/ch2.xhtml", "Text/ch2.xhtml") == all)
        #expect(try await titles("OEBPS/Text/ch 2.xhtml", "Text/ch 2.xhtml") == all)
    }

    @Test("a percent-encoded space in a spine href")
    func hrefEncodedSpace() async throws {
        #expect(try await titles("OEBPS/Text/ch 2.xhtml", "Text/ch%202.xhtml") == all)
    }

    @Test("a percent-encoded Cyrillic spine href")
    func hrefCyrillic() async throws {
        #expect(try await titles("OEBPS/\u{413}\u{43B}\u{430}\u{432}\u{430}.xhtml", "%D0%93%D0%BB%D0%B0%D0%B2%D0%B0.xhtml") == all)
    }

    @Test("a spine href with an encoded character and a plus")
    func hrefEncodedAndPlus() async throws {
        #expect(try await titles("OEBPS/a+b c.xhtml", "a+b%20c.xhtml") == all)
    }

    @Test("a plus written for a space in a spine href")
    func hrefPlusForSpace() async throws {
        #expect(try await titles("OEBPS/Text/ch 2.xhtml", "Text/ch+2.xhtml") == all)
        #expect(try await titles("OEBPS/Text/Ch 2.xhtml", "text/ch+2.xhtml") == all)
        #expect(try await read([("a b.xhtml", "space"), ("A+b.xhtml", "plus")], ["a+b.xhtml#x"]) == ["plus"], "the plus first, in any case")
    }

    @Test("a spine href out of the package's folder")
    func hrefOutOfFolder() async throws {
        #expect(try await titles("OEBPS/Text/ch2.xhtml", "../Text/ch2.xhtml", opfPath: "OEBPS/package/content.opf") == all)
    }

    @Test("a spine href that starts with a dot")
    func hrefDot() async throws {
        #expect(try await titles("OEBPS/ch2.xhtml", "./ch2.xhtml") == all)
    }

    @Test("a spine href in another case")
    func hrefOtherCase() async throws {
        #expect(try await titles("OEBPS/Text/Ch2.xhtml", "text/ch2.xhtml") == all)
    }

    @Test("a spine href with a fragment")
    func hrefFragment() async throws {
        #expect(try await titles("OEBPS/ch2.xhtml", "ch2.xhtml#start") == all)
    }

    /// The hrefs of `spine` over the archive's `files` (path under OEBPS to title).
    private func read(_ files: [(String, String)], _ spine: [String], nav: String = "") async throws -> [String] {
        try await withTempDir { dir in
            try await parse(try TestEpub.write(
                dir, files.map { ("OEBPS/\($0.0)", chapter($0.1)) },
                manifest: nav + spine.enumerated().map { TestEpub.doc("c\($0.offset)", $0.element) }.joined(),
                spine: spine.indices.map { "c\($0)" } + (nav.isEmpty ? [] : ["nav"])
            ), dir).chapters.map(\.title)
        }
    }

    @Test("the name as written goes before the decoded one, the decoded one before another case")
    func orderOfNames() async throws {
        let files = [("A 1.xhtml", "upper"), ("a 1.xhtml", "decoded"), ("a%201.xhtml", "as written")]
        #expect(try await read(files, ["a%201.xhtml"]) == ["as written"])
        #expect(try await read(files.dropLast(), ["a%201.xhtml"]) == ["decoded"])
    }

    @Test("a file two spine items now lead to is read once, at the first of them")
    func fileReadOnce() async throws {
        #expect(try await read([("a.xhtml", "A"), ("b.xhtml", "B")], ["a.xhtml#one", "b.xhtml", "a.xhtml#two"]) == ["A", "B"])
    }

    @Test("a file read today keeps its place and is not read again through another href")
    func fileKeepsItsPlace() async throws {
        let files = [("a.xhtml", "A"), ("b.xhtml", "B")]
        #expect(try await read(files, ["./a.xhtml", "b.xhtml", "a.xhtml"]) == ["B", "A"], "the file comes later in the spine")
        #expect(try await read(files, ["a.xhtml", "b.xhtml", "a.xhtml#end", "A.XHTML"]) == ["A", "B"], "the file comes earlier in the spine")
    }

    @Test("a file the spine names twice as it is written is read twice, as before")
    func fileNamedTwice() async throws {
        #expect(try await read([("a.xhtml", "A"), ("b.xhtml", "B")], ["a.xhtml", "b.xhtml", "a.xhtml"]) == ["A", "B", "A"])
    }

    @Test("the navigation document does not become a chapter through another href")
    func navIsNoChapter() async throws {
        let files = [("nav.xhtml", "Contents"), ("a.xhtml", "A")]
        #expect(try await read(files, ["nav.xhtml#toc", "a.xhtml"], nav: TestEpub.doc("nav", "nav.xhtml", #"properties="nav""#)) == ["A"])
        #expect(try await read(files, ["nav.xhtml#toc", "a.xhtml"], nav: TestEpub.doc("nav", "./nav.xhtml", #"properties="nav""#)) == ["A"],
                "its own href is resolved too")
    }

    @Test("a found chapter's pictures are looked up from the folder its file is in")
    func foundChaptersPictures() async throws {
        try await withTempDir { dir in
            let book = try await parse(try TestEpub.write(
                dir,
                [ // The same name elsewhere, first in the archive: what a lookup by name alone would show.
                    ("OEBPS/Other/p.png", TestEpub.picture("WRONG")),
                    ("OEBPS/My Text/p.png", TestEpub.picture("RIGHT")),
                    ("OEBPS/My Text/ch1.xhtml", chapter("One", #"<div><img src="p.png" alt="a picture"/></div>"#)),
                ],
                manifest: TestEpub.doc("c1", "../My%20Text/ch1.xhtml"), spine: ["c1"], opfPath: "OEBPS/package/content.opf"
            ), dir)
            #expect(try pictures(book) == [["RIGHT"]])
        }
    }

    @Test("a found cover page does not repeat the library cover in chapter 1")
    func foundCoverPage() async throws {
        try await withTempDir { dir in
            // The manifest is in lower case throughout; the page names the picture as the archive does.
            let book = try await parse(try TestEpub.write(
                dir,
                [("OEBPS/Text/Cover.xhtml", html(#"<div><img src="../Images/Cover.png" alt="Cover"/></div>"#)),
                 ("OEBPS/Images/Cover.png", TestEpub.picture("COVER")), ("OEBPS/Text/ch1.xhtml", chapter("One"))],
                manifest: TestEpub.doc("cover", "text/cover.xhtml") + TestEpub.doc("c1", "Text/ch1.xhtml") +
                    #"<item id="i" href="images/cover.png" media-type="image/png" properties="cover-image"/>"#,
                spine: ["cover", "c1"]
            ), dir)
            #expect(try TestEpub.content(try #require(book.coverPath)) == "COVER")
            #expect(book.chapters.map(\.title) == ["One"])
            #expect(try pictures(book) == [[]])
        }
    }
}

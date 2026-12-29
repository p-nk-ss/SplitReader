import Foundation
import Testing
@testable import MirrolitCore

/// Images the parser used to lose (found on a device with Gutenberg's illustrated "Alice", #28885):
/// every image in a chapter file without an h1–h3 (that edition has none), every image before a
/// heading, and whole files holding only images (plates, cover/title pages).
///
/// Image-only files deliberately do NOT become chapters: that would renumber the chapters of every
/// book with an image cover page, and saved positions/bookmarks/excerpts address chapters by index.
/// Their images go to the start of the next text chapter (the end of the previous one at the end).
///
/// Kotlin's two `ImageStore.stage` cases (move / copy) are
/// `ImageStoreTests.stageWithMove` / `stageWithoutMove`.
@Suite struct EpubParserImagesTests {
    private let png = Data(EpubFixtures.png + [1, 2, 3])

    private func html(_ body: String) -> String {
        #"<?xml version="1.0" encoding="utf-8"?><html xmlns="http://www.w3.org/1999/xhtml"><head><title>t</title></head><body>\#(body)</body></html>"#
    }

    private func p(_ n: Int, _ tag: String) -> String {
        (1...n).map { "<p>\(tag) paragraph \($0) with enough words to count.</p>" }.joined()
    }

    private func img(_ name: String) -> String {
        #"<div class="figright"><img src="\#(name)" alt="x"/><span class="caption">Caption \#(name)</span></div>"#
    }

    /// Writes an EPUB whose spine is `files` in order; images a.png..d.png are always present.
    private func epub(_ dir: URL, _ files: String..., cover: String? = nil, svg: Bool = false, extra: [ZipEntrySpec] = []) throws -> URL {
        let f = EpubFixtures.bookFile(in: dir)
        var entries = [EpubFixtures.mimetype, EpubFixtures.container]
        for (i, body) in files.enumerated() { entries.append(ZipEntrySpec("OEBPS/c\(i).xhtml", html(body))) }
        for n in ["a", "b", "c", "d"] { entries.append(ZipEntrySpec("OEBPS/\(n).png", png + Data(n.utf8))) }
        if svg { entries.append(ZipEntrySpec("OEBPS/t.svg", #"<svg xmlns="http://www.w3.org/2000/svg"/>"#)) }
        entries.append(contentsOf: extra)
        let manifest = files.indices.map { #"<item id="c\#($0)" href="c\#($0).xhtml" media-type="application/xhtml+xml"/>"# }.joined() +
            ["a", "b", "c", "d"].map { n in
                let prop = cover == "\(n).png" ? #" properties="cover-image""# : ""
                return #"<item id="\#(n)" href="\#(n).png" media-type="image/png"\#(prop)/>"#
            }.joined() + (svg ? #"<item id="t" href="t.svg" media-type="image/svg+xml"/>"# : "")
        let spine = files.indices.map { #"<itemref idref="c\#($0)"/>"# }.joined()
        entries.append(EpubFixtures.opf(manifest: manifest, spine: spine))
        try writeZip(f, entries)
        return f
    }

    private func parse(_ file: URL, _ dir: URL, _ parser: EpubParser = EpubParser()) async throws -> Book {
        try await parser.parse(EpubFixtures.source(file), in: EpubFixtures.environment(dir))
    }

    @Test("images in a chapter without a heading are kept, anchored where they appear")
    func headlessChapterImages() async throws {
        try await withTempDir { dir in
            let book = try await parse(try epub(dir, p(2, "A") + img("a.png") + p(2, "B")), dir)
            #expect(book.chapters.count == 1)
            #expect(book.chapters[0].images.map(\.anchorParagraph) == [2])
        }
    }

    @Test("an image-only file between chapters goes to the start of the next chapter, not a new chapter")
    func imageOnlyFileBetweenChapters() async throws {
        try await withTempDir { dir in
            let book = try await parse(try epub(dir, "<h1>One</h1>" + p(3, "A"), img("a.png") + img("b.png"), "<h1>Three</h1>" + p(3, "C")), dir)
            #expect(book.chapters.count == 2, "no chapter added for the plates")
            #expect(book.chapters[1].images.map(\.anchorParagraph) == [0, 0])
            #expect(book.chapters[0].images.isEmpty)
        }
    }

    @Test("an image cover page does not renumber the chapters")
    func imageCoverPageKeepsNumbering() async throws {
        try await withTempDir { dir in
            let book = try await parse(try epub(dir, img("a.png"), "<h1>One</h1>" + p(2, "A"), "<h1>Two</h1>" + p(2, "B")), dir)
            #expect(book.chapters.count == 2)
            #expect(scalarsEqual(book.chapters[0].title, "One"))
            #expect(book.chapters[0].images.map(\.anchorParagraph) == [0])
        }
    }

    @Test("an image-only file at the end goes to the end of the last chapter")
    func imageOnlyFileAtTheEnd() async throws {
        try await withTempDir { dir in
            let book = try await parse(try epub(dir, "<h1>One</h1>" + p(3, "A"), img("c.png")), dir)
            #expect(book.chapters.count == 1)
            #expect(book.chapters[0].images.map(\.anchorParagraph) == [3])
        }
    }

    @Test("an image before the heading opens its chapter")
    func imageBeforeHeading() async throws {
        try await withTempDir { dir in
            let book = try await parse(try epub(dir, img("d.png") + "<h1>One</h1>" + p(2, "A")), dir)
            #expect(book.chapters.count == 1)
            #expect(book.chapters[0].images.map(\.anchorParagraph) == [0])
        }
    }

    @Test("the cover page does not repeat the library cover in chapter 1")
    func coverPageNotRepeated() async throws {
        try await withTempDir { dir in
            let book = try await parse(try epub(dir, img("a.png"), "<h1>One</h1>" + p(2, "A"), cover: "a.png"), dir)
            #expect(book.chapters.count == 1)
            #expect(book.chapters[0].images.isEmpty)
        }
    }

    @Test("an SVG title page is skipped, not shown as an empty slot")
    func svgTitlePageSkipped() async throws {
        try await withTempDir { dir in
            let book = try await parse(try epub(dir, img("t.svg"), "<h1>One</h1>" + p(2, "A"), svg: true), dir)
            #expect(book.chapters[0].images.isEmpty)
        }
    }

    @Test("a drop-cap image inside text stays a letter, not an illustration")
    func dropCapStaysALetter() async throws {
        try await withTempDir { dir in
            let book = try await parse(try epub(dir, #"<p><img src="a.png" alt="C"/>hapter text that starts with a drop cap and goes on.</p>"# + p(1, "B")), dir)
            #expect(book.chapters[0].images.isEmpty)
            #expect(book.chapters[0].paragraphs[0].unicodeScalars.starts(with: "Chapter text".unicodeScalars), "\(book.chapters[0].paragraphs[0])")
        }
    }

    @Test("a book of only images gets one chapter holding them")
    func onlyImagesOneChapter() async throws {
        try await withTempDir { dir in
            let book = try await parse(try epub(dir, img("a.png"), img("b.png")), dir)
            #expect(book.chapters.count == 1)
            #expect(book.chapters[0].images.count == 2)
        }
    }

    // PRS-016: a chapter without a heading of its own is named by its number, never left blank
    // (the picker showed an empty row XIII for Alice #28885's text before "THE END").
    @Test("text before a heading is a chapter named by its number")
    func textBeforeHeadingIsNumbered() async throws {
        try await withTempDir { dir in
            let book = try await parse(try epub(dir, "<h1>One</h1>" + p(2, "A"), p(1, "Lead") + "<h1>THE END</h1>" + p(1, "B")), dir)
            #expect(scalarsEqual(book.chapters.map(\.title), ["One", "Chapter 2", "THE END"]))
            #expect(book.chapters.map(\.index) == [0, 1, 2])
            #expect(book.chapters[1].paragraphs.count == 1)
        }
    }

    @Test("a book of only images has a chapter named by its number")
    func onlyImagesChapterNamed() async throws {
        try await withTempDir { dir in
            let book = try await parse(try epub(dir, img("a.png"), img("b.png")), dir)
            #expect(book.chapters.count == 1)
            #expect(scalarsEqual(book.chapters.first?.title ?? "", "Chapter 1"))
        }
    }

    @Test("an SVG is skipped before the heading and without one, and stays a slot after it")
    func svgOnlyAfterTheHeading() async throws {
        try await withTempDir { dir in
            let book = try await parse(try epub(
                dir, p(1, "A") + img("t.svg") + p(1, "B"),
                img("t.svg") + "<h1>Two</h1>" + p(1, "C") + img("t.svg") + p(1, "D"),
                svg: true
            ), dir)
            #expect(book.chapters[0].images == [])
            #expect(book.chapters[1].images.map(\.anchorParagraph) == [1])
        }
    }

    // Swift only: an SVG or markup picture is kept only after the heading of a text chapter.
    @Test("an SVG after a heading is kept; on a page of its own it is dropped; a .png of markup is dropped")
    func svgAndMarkupRule() async throws {
        try await withTempDir { dir in
            let afterHeading = try await parse(try epub(dir, "<h1>One</h1>" + p(1, "A") + img("t.svg") + p(1, "B"), svg: true), dir)
            #expect(afterHeading.chapters.first?.images.map(\.anchorParagraph) == [1], "after a heading the SVG stays")

            let ownPage = try await parse(try epub(dir, img("t.svg"), "<h1>One</h1>" + p(1, "A"), svg: true), dir)
            #expect(ownPage.chapters.first?.images.isEmpty == true, "an SVG page of its own is dropped")

            // By its name alone: these bytes do not start with "<", so only the .svg suffix drops it.
            let named = ZipEntrySpec("OEBPS/n.svg", "\n<svg xmlns=\"http://www.w3.org/2000/svg\"/>")
            let namedPage = try await parse(try epub(dir, img("n.svg"), "<h1>One</h1>" + p(1, "A"), extra: [named]), dir)
            #expect(namedPage.chapters.first?.images.isEmpty == true, "a .svg page of its own is dropped by its name")

            let markup = ZipEntrySpec("OEBPS/m.png", #"<svg xmlns="http://www.w3.org/2000/svg"/>"#)
            let markupPage = try await parse(try epub(dir, img("m.png"), "<h1>One</h1>" + p(1, "A"), extra: [markup]), dir)
            #expect(markupPage.chapters.first?.images.isEmpty == true, "a .png whose bytes start with < is dropped")

            let picture = ZipEntrySpec("OEBPS/m.png", png)
            let picturePage = try await parse(try epub(dir, img("m.png"), "<h1>One</h1>" + p(1, "A"), extra: [picture]), dir)
            #expect(picturePage.chapters.first?.images.count == 1, "the same page with picture bytes is kept")
        }
    }

    // Swift only: manifest ids and nav ids are exact too (Kotlin's associate / toSet keys).
    @Test("ids are looked up scalar by scalar: an NFD idref finds neither an NFC id nor an NFC nav id")
    func idsAreExact() async throws {
        try await withTempDir { dir in
            let nfc = "caf\u{E9}", nfd = "cafe\u{301}"
            func book(manifest: String, spine: String, chapters: [(String, String)]) throws -> URL {
                let f = EpubFixtures.bookFile(in: dir)
                try writeZip(f, [EpubFixtures.mimetype, EpubFixtures.container]
                    + chapters.map { ZipEntrySpec("OEBPS/\($0.0)", html($0.1)) }
                    + [EpubFixtures.opf(manifest: manifest, spine: spine)])
                return f
            }
            func item(_ id: String, _ href: String, _ props: String = "") -> String {
                #"<item id="\#(id)" href="\#(href)" media-type="application/xhtml+xml"\#(props)/>"#
            }
            // Only an NFC id: the NFD idref names nothing.
            let missing = try book(
                manifest: item("c0", "c0.xhtml") + item(nfc, "c1.xhtml"),
                spine: #"<itemref idref="c0"/><itemref idref="\#(nfd)"/>"#,
                chapters: [("c0.xhtml", "<h1>One</h1>" + p(1, "A")), ("c1.xhtml", "<h1>Two</h1>" + p(1, "B"))]
            )
            #expect(scalarsEqual(try await parse(missing, dir).chapters.map(\.title), ["One"]))

            // The NFC id is the nav document, the NFD id a chapter: the NFD idref is read, the nav is not.
            let nav = try book(
                manifest: item("c0", "c0.xhtml") + item(nfc, "nav.xhtml", #" properties="nav""#) + item(nfd, "c1.xhtml"),
                spine: #"<itemref idref="c0"/><itemref idref="\#(nfc)"/><itemref idref="\#(nfd)"/>"#,
                chapters: [("c0.xhtml", "<h1>One</h1>" + p(1, "A")), ("nav.xhtml", "<h1>Contents</h1>" + p(1, "N")),
                           ("c1.xhtml", "<h1>Two</h1>" + p(1, "B"))]
            )
            #expect(scalarsEqual(try await parse(nav, dir).chapters.map(\.title), ["One", "Two"]))
        }
    }

    // Swift only: a Swift String key matches by canonical equivalence; Kotlin's map lookups are exact.
    @Test("names are looked up scalar by scalar: an NFD href or src does not find an NFC entry")
    func namesAreExact() async throws {
        try await withTempDir { dir in
            let f = EpubFixtures.bookFile(in: dir)
            let nfc = "caf\u{E9}", nfd = "cafe\u{301}"
            try writeZip(f, [
                EpubFixtures.mimetype, EpubFixtures.container,
                ZipEntrySpec("OEBPS/c0.xhtml", html("<h1>One</h1>" + p(1, "A") + img("\(nfd).png") + p(1, "B"))),
                ZipEntrySpec("OEBPS/\(nfc).xhtml", html("<h1>Two</h1>" + p(1, "C"))),
                ZipEntrySpec("OEBPS/\(nfc).png", png),
                EpubFixtures.opf(
                    manifest: #"<item id="c0" href="c0.xhtml" media-type="application/xhtml+xml"/><item id="c1" href="\#(nfd).xhtml" media-type="application/xhtml+xml"/>"#,
                    spine: #"<itemref idref="c0"/><itemref idref="c1"/>"#
                ),
            ])
            let book = try await parse(f, dir)
            #expect(scalarsEqual(book.chapters.map(\.title), ["One"]), "the NFD href must not find the NFC chapter file")
            #expect(book.chapters.first?.images.isEmpty == true, "the NFD src must not find the NFC picture")
        }
    }

    // ── One picture used many times (an ornament under every chapter heading) ────────────────────

    private func chapter(_ n: Int, _ picture: String) -> String { "<h1>Chapter \(n)</h1>" + p(2, "C\(n)") + img(picture) }

    @Test("a picture used in every chapter is staged once, and every chapter shows it")
    func pictureStagedOnce() async throws {
        try await withTempDir { dir in
            let file = try epub(dir, chapter(1, "a.png"), chapter(2, "a.png"), chapter(3, "a.png"))
            let images = try EpubFixtures.environment(dir).filesDir.appendingPathComponent("images", isDirectory: true)
            let hash = stableId(file.absoluteString)
            let temps = ClosureValue()
            let parser = EpubParser(afterPictures: {
                let names = (try? FileManager.default.contentsOfDirectory(atPath: images.path)) ?? []
                temps.set(names.filter { $0.hasPrefix(hash) && $0.kotlinContains(".part-") }.count)
            })

            let book = try await parse(file, dir, parser)

            #expect(temps.value == 1, "temp copies of the one picture")
            let paths = book.chapters.map { $0.images.first?.path ?? "" }
            #expect(paths.count == 3)
            #expect(Set(paths).count == 1)
            #expect(try Data(contentsOf: URL(fileURLWithPath: paths[0])) == png + Data("a".utf8))
        }
    }

    @Test("a picture that is also the cover is saved as both")
    func pictureAlsoCover() async throws {
        try await withTempDir { dir in
            let book = try await parse(try epub(dir, chapter(1, "a.png"), chapter(2, "a.png"), cover: "a.png"), dir)

            let coverPath = try #require(book.coverPath)
            #expect(try Data(contentsOf: URL(fileURLWithPath: coverPath)) == png + Data("a".utf8))
            for ch in book.chapters {
                #expect(ch.images.count == 1)
                #expect(try Data(contentsOf: URL(fileURLWithPath: ch.images[0].path)) == png + Data("a".utf8))
            }
        }
    }

    @Test("a picture used after a heading and again on a page of its own is in both places")
    func pictureInBothPlaces() async throws {
        // The second use is not after a heading: its file is looked at again (SVG check) after
        // the first use has already taken it out of the scratch folder.
        try await withTempDir { dir in
            let book = try await parse(try epub(dir, chapter(1, "a.png"), img("a.png"), chapter(2, "b.png")), dir)

            #expect(book.chapters.count == 2)
            let a = try #require(book.chapters[0].images.first?.path)
            #expect(book.chapters[0].images.count == 1)
            // b.png, after the heading, is the second.
            #expect(book.chapters[1].images.count == 2)
            #expect(book.chapters[1].images.first?.path == a)
            #expect(try Data(contentsOf: URL(fileURLWithPath: a)) == png + Data("a".utf8))
        }
    }
}

/// A value set from a `@Sendable` closure and read after it ran.
final class ClosureValue: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = -1
    var value: Int { lock.withLock { stored } }
    func set(_ v: Int) { lock.withLock { stored = v } }
}

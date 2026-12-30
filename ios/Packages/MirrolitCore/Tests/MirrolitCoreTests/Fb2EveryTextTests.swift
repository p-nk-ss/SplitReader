import Foundation
import Testing
@testable import MirrolitCore

/// A port of `Fb2EveryTextTest.kt`. Every text and picture of an FB2 section is read, where the book has
/// it, and no chapter is added, removed or renumbered by it: a chapter is still a section with a `<p>`,
/// `<v>` or `<subtitle>` of its own. What the Kotlin cases say of saved places (`earlier`) has no
/// counterpart here.
@Suite struct Fb2EveryTextTests {

    private func document(_ xml: String, maxBytes: Int64 = 100_000_000) throws -> Fb2Document {
        let builder = Fb2DocumentBuilder(maxBytes: maxBytes, maxBinaryBytes: 100_000_000)
        let input = InputStream(data: Data("<FictionBook>\(xml)</FictionBook>".utf8))
        try readKXmlEvents(input, maxTextBytes: 200_000_000) { event in
            switch event {
            case let .startTag(name, attributes):
                func value(_ n: String) -> String? { attributes.first { $0.name == n }?.value }
                try builder.accept(.start(name: name, href: value("href"), id: value("id"), label: value("name")))
            case let .text(text): try builder.accept(.text(text))
            case let .endTag(name): try builder.accept(.end(name: name))
            }
        }
        return builder.finish()
    }

    /// `title: paragraph | [picture] | …` of every chapter, the size of the epigraph after it when it has one.
    private func read(_ body: String) throws -> [String] {
        try document("<body>\(body)</body>").chapters.enumerated().map { i, ch in
            #expect(i == ch.index)
            let texts = (0...ch.paragraphs.count).flatMap { p in
                ch.imageRefs.filter { $0.anchor == p }.map { "[\($0.id)]" } + (p < ch.paragraphs.count ? [ch.paragraphs[p]] : [])
            }
            return "\(ch.title): \(texts.joined(separator: " | "))" + (ch.epigraphCount > 0 ? " (\(ch.epigraphCount))" : "")
        }
    }

    private func expectRead(_ body: String, _ expected: [String], _ comment: String = "", _ location: SourceLocation = #_sourceLocation) throws {
        let got = try read(body)
        #expect(scalarsEqual(got, expected), "\(comment) \(got)", sourceLocation: location)
    }

    /// The title of every chapter with its paragraphs.
    private func expectChapters(_ xml: String, _ expected: [(String, [String])], _ location: SourceLocation = #_sourceLocation) throws {
        let got = try document(xml).chapters
        #expect(got.count == expected.count && zip(got, expected).allSatisfy { scalarsEqual($0.title, $1.0) && scalarsEqual($0.paragraphs, $1.1) },
                "\(got.map { ($0.title, $0.paragraphs) })", sourceLocation: location)
    }

    private func title(_ t: String) -> String { "<title><p>\(t)</p></title>" }
    private func chapter(_ t: String, _ text: String? = nil) -> String { "<section>\(title(t))<p>\(text ?? "text \(t)")</p></section>" }
    private let epigraph = "<epigraph><p>EPI</p><text-author>AUTH</text-author></epigraph>"
    private func image(_ id: String) -> String { "<image href=\"\(id)\"/>" }

    // ── (a) what a wrapper section holds opens the first chapter inside it ──

    @Test("a part's epigraph and picture open its first chapter")
    func partOpensItsFirstChapter() throws {
        try expectRead(chapter("Zero") + "<section>\(title("Part"))\(epigraph)\(image("pic"))\(chapter("One"))\(chapter("Two"))</section>",
                       ["Zero: text Zero", "Part · One: EPI | AUTH | [pic] | text One (2)", "Part · Two: text Two"])
    }

    @Test("parts in parts open the chapter from the outermost in, after the book's own epigraph")
    func partsInParts() throws {
        try expectRead(
            "<epigraph><p>BOOK</p></epigraph><section>\(title("A"))<epigraph><p>a</p></epigraph>\(image("a"))" +
                "<section>\(title("B"))<epigraph><p>b</p></epigraph>" +
                "<section>\(title("One"))<epigraph><p>own</p></epigraph>\(image("b"))<p>text</p></section></section></section>",
            ["A · B · One: BOOK | a | [a] | b | own | [b] | text (4)"]
        )
    }

    @Test("a part with text of its own is a chapter and keeps what it holds")
    func partWithText() throws {
        // As before, it comes after the chapters inside it: chapter numbers are saved.
        try expectRead("<section>\(title("Part"))\(epigraph)\(image("pic"))<p>intro</p>\(chapter("One"))</section>",
                       ["Part · One: text One", "Part: EPI | AUTH | [pic] | intro (2)"])
        // Even when its text comes only after them.
        try expectRead(
            "<section>\(title("Part"))\(epigraph)\(chapter("One"))<table><tr><td>row</td></tr></table>\(image("pic"))\(chapter("Two"))<p>tail</p></section>",
            ["Part · One: text One", "Part · Two: text Two", "Part: EPI | AUTH | row | [pic] | tail (2)"]
        )
    }

    @Test("an epigraph out of its place joins the one the part has, in their order")
    func epigraphOutOfPlace() throws {
        try expectRead("<section>\(title("Part"))\(epigraph)<section>\(image("pic"))</section><epigraph><p>late</p></epigraph><p>tail</p></section>",
                       ["Part: EPI | AUTH | [pic] | late | tail (3)"])
    }

    @Test("what a part holds between its chapters opens the next one, after the last one closes it")
    func betweenChapters() throws {
        try expectRead("<section>\(title("Part"))\(chapter("One"))\(image("between"))\(chapter("Two"))\(image("after"))</section>",
                       ["Part · One: text One", "Part · Two: [between] | text Two | [after]"])
    }

    // ── (b) a section without text makes no chapter ──

    @Test("a section of a picture or a table opens the next chapter, its title first")
    func plateOpensTheNext() throws {
        try expectRead(
            chapter("One") + "<section>\(title("Plate"))\(image("pic"))</section>" + chapter("Two") +
                "<section><table><tr><td>a</td><td>b</td></tr></table></section>" + chapter("Three"),
            ["One: text One", "Two: Plate | [pic] | text Two", "Three: a — b | text Three"]
        )
    }

    @Test("with no chapter after it, it closes the last one")
    func plateClosesTheLast() throws {
        try expectRead(
            "<section>\(title("One"))\(epigraph)<p>text One</p></section><section>\(title("Plate"))\(image("p1"))</section><section>\(image("p2"))</section>",
            ["One: EPI | AUTH | text One | Plate | [p1] | [p2] (2)"]
        )
    }

    @Test("a section of an epigraph alone or an annotation alone makes no chapter either")
    func epigraphOrAnnotationAlone() throws {
        try expectRead("<section>\(epigraph)</section><section>\(title("Note"))<annotation><p>about</p></annotation></section>" + chapter("One"),
                       ["One: EPI | AUTH | Note | about | text One (2)"])
    }

    @Test("plates before a part come before what the part holds, a part of plates keeps its title")
    func platesBeforeAPart() throws {
        try expectRead(
            "<section>\(image("p0"))</section><section>\(title("Plates"))<section>\(title("Map"))\(image("p1"))</section></section>" +
                "<section>\(title("Part"))\(epigraph)\(chapter("One"))</section>",
            ["Part · One: [p0] | Plates | Map | [p1] | EPI | AUTH | text One"]
        )
    }

    @Test("a plate inside a section with text stays where it stands")
    func plateInsideText() throws {
        try expectRead(
            "<section>\(title("One"))<p>before</p><section>\(title("Plate"))\(image("pic"))</section><p>after</p><section>\(image("end"))</section></section>",
            ["One: before | Plate | [pic] | after | [end]"]
        )
        try expectRead("<section>\(title("One"))<p>before</p><section>\(title("Plate"))\(image("p1"))</section>\(image("p2"))<p>after</p></section>",
                       ["One: before | Plate | [p1] | [p2] | after"])
        // Also after a chapter inside has taken what waited before them all.
        try expectRead("<section>\(image("p0"))</section><section>\(title("Part"))\(chapter("One"))<p>x</p><section>\(image("p1"))</section><p>tail</p></section>",
                       ["Part · One: [p0] | text One", "Part: x | [p1] | tail"])
        try expectRead("<section>\(title("One"))<section>\(image("pic"))</section><p>after</p></section>", ["One: [pic] | after"])
    }

    @Test("a section of a title alone opens the next chapter with it, or closes the last")
    func titleAlone() throws {
        try expectRead(
            "<section>\(title("I"))</section><section>\(title("II"))</section>" + chapter("One") +
                "<section>\(title("Part"))<section>\(title("III"))</section>\(chapter("Two"))</section>" +
                "<section>\(title("Part 2"))<section>\(title("End"))</section></section>",
            ["One: I | II | text One", "Part · Two: III | text Two | Part 2 | End"]
        )
        try expectRead("<section>\(title("One"))<p>a</p><section>\(title("I"))</section>\(image("pic"))<p>b</p></section>", ["One: a | I | [pic] | b"])
        // The number of an empty footnote is not text; one with a picture has something to number.
        try expectChapters(
            "<body>\(chapter("One"))</body><body name=\"notes\"><section>\(title("1"))</section>\(chapter("2", "note"))" +
                "<section>\(title("3"))\(image("p"))</section>\(chapter("4", "note"))<section>\(title("5"))</section></body>",
            [("One", ["text One"]), ("2", ["note"]), ("4", ["3", "note"])]
        )
        // A name of blanks alone names nothing (Kotlin's isBlank: a no-break space is one).
        try expectChapters("<body name=\"\u{A0}\"><section>\(title("1"))</section>\(chapter("2", "note"))</body>", [("2", ["1", "note"])])
        try expectRead("<section>\(title("Empty"))<section>\(title("Too"))</section></section>", [], "titles alone are no book")
    }

    @Test("a book of nothing else is one chapter")
    func bookOfNothingElse() throws {
        try expectRead(
            "\(epigraph)<section>\(title("Map"))\(image("p1"))</section><section><table><tr><td>a</td><td>b</td></tr></table>\(image("p2"))</section>",
            ["Chapter 1: EPI | AUTH | Map | [p1] | a — b | [p2] (2)"]
        )
    }

    @Test("what ends a body stays in it, the notes begin with their first note")
    func endOfABody() throws {
        try expectChapters(
            "<body>\(chapter("One"))<section>\(title("Map"))\(image("m"))</section></body>" +
                "<body>\(title("Notes"))<section>\(title("1"))<p>note</p></section><section>\(title("2"))<table><tr><td>t</td></tr></table></section></body>",
            [("One", ["text One", "Map"]), ("1", ["note", "2", "t"])]
        )
        // A body without a chapter has no last one: its plate opens the next body's first.
        try expectChapters("<body>\(chapter("One"))</body><body><section>\(title("Map"))\(image("m"))</section></body><body>\(chapter("Two"))</body>",
                           [("One", ["text One"]), ("Two", ["Map", "text Two"])])
        try expectChapters("<body><section>\(title("Map"))\(image("m"))</section></body><body>\(chapter("One"))</body>", [("One", ["Map", "text One"])])
    }

    // ── (c) the author's line ──

    @Test("the author's line of a letter or a poem is a paragraph in its place")
    func authorsLine() throws {
        try expectRead(
            "<section>\(title("One"))<p>text</p><cite><p>letter</p><text-author>brother</text-author></cite>" +
                "<poem><stanza><v>verse</v></stanza><text-author>poet</text-author></poem><p>end</p></section>",
            ["One: text | letter | brother | verse | poet | end"]
        )
        // A <p> in it is read as one already.
        try expectRead("<section>\(title("One"))<cite><p>letter</p><text-author><p>brother</p></text-author></cite></section>", ["One: letter | brother"])
        try expectRead("<section><text-author> </text-author></section>", [], "no chapter comes of it")
        try expectRead("<section>\(title("One"))<poem><text-author>who</text-author></poem></section>" + chapter("Two"), ["Two: One | who | text Two"])
    }

    // ── (d) tables and a section's annotation ──

    @Test("table rows are paragraphs in place, header rows and numbers too")
    func tableRows() throws {
        try expectRead(
            "<section>\(title("One"))<p>text</p><table><tr><th>Year</th><th>Event</th></tr><tr><td> 1812 </td><td/><td>w<strong>ar</strong></td></tr>" +
                "<tr><td> </td></tr><tr><td>end</td><td>7</td></tr><tr><td>\(image("pic"))with picture</td></tr></table><p>end</p></section>",
            ["One: text | Year — Event | 1812 — war | end — 7 | [pic] | with picture | end"]
        )
    }

    @Test("paragraphs in a cell are read as before, the text around them beside them")
    func paragraphsInACell() throws {
        try expectRead("<section>\(title("One"))<table><tr><td>a</td><td><p>b</p>c</td><td>d</td></tr><tr><td><p>e</p></td></tr></table></section>",
                       ["One: a | b | c — d | e"])
        try expectRead("<section>\(title("One"))<p>x <table><tr><td>y</td></tr></table> z</p></section>", ["One: x y z"], "a table in a paragraph is that paragraph's text")
    }

    @Test("a table in a quote of the epigraph belongs to the epigraph")
    func tableInTheEpigraph() throws {
        try expectRead("<section>\(title("One"))<epigraph><cite><p>q</p><table><tr><td>a</td><td>b</td></tr></table></cite></epigraph><p>text</p></section>",
                       ["One: q | a — b | text (2)"])
    }

    @Test("a section's annotation is its text, the book's is its description")
    func annotations() throws {
        let doc = try document(
            "<description><title-info><annotation><p>About the book.</p></annotation></title-info></description>" +
                "<body><section>\(title("One"))\(epigraph)<annotation><p>About</p><poem><stanza><v>the chapter</v></stanza></poem></annotation><p>text</p></section></body>"
        )
        #expect(scalarsEqual(doc.annotation.kotlinTrim(), "About the book."))
        #expect(doc.chapters.map(\.paragraphs) == [["EPI", "AUTH", "About", "the chapter", "text"]])
        #expect(doc.chapters.map(\.epigraphCount) == [2])
    }

    @Test("cells count against the text budget, and what joins them")
    func cellsCount() throws {
        func table(_ cells: Int) -> String { "<body><section><p>x</p><table><tr>\(String(repeating: "<td>a</td>", count: cells))</tr></table></section></body>" }
        #expect(try document(table(10), maxBytes: 76).chapters.map(\.paragraphs.count) == [2]) // 11 letters, 9 joints of 3
        #expect(throws: BookTooLargeException.self) { try document(table(10), maxBytes: 74) }
        let a = String(repeating: "a", count: 50)
        #expect(throws: BookTooLargeException.self) { try document("<body><section><annotation><p>\(a)</p></annotation></section></body>", maxBytes: 98) }
        #expect(try document("<body/>").chapters.isEmpty)
    }

    // ── (f) the rest ──

    @Test("an epigraph after other text stays after it")
    func epigraphAfterText() throws {
        try expectRead("<section>\(title("One"))<p>a</p>\(epigraph)<p>b</p></section>", ["One: a | EPI | AUTH | b"])
        try expectRead("<section>\(title("Part"))<table><tr><td>row</td></tr></table>\(chapter("One"))\(epigraph)<p>tail</p></section>",
                       ["Part · One: text One", "Part: row | EPI | AUTH | tail"])
        // One at the end of a body was the next body's, so it still is.
        try expectChapters("<body>\(chapter("One"))<epigraph><p>late</p></epigraph></body><body>\(chapter("Two"))</body>",
                           [("One", ["text One"]), ("Two", ["late", "text Two"])])
        // Swift only: unless an epigraph of a body was read before it, or it is of a kind that is new.
        try expectChapters("<body><epigraph><p>first</p></epigraph>\(chapter("One"))<epigraph><p>late</p></epigraph></body><body>\(chapter("Two"))</body>",
                           [("One", ["first", "text One", "late"]), ("Two", ["text Two"])])
        try expectChapters("<body>\(chapter("One"))<epigraph><date>late</date></epigraph></body><body>\(chapter("Two"))</body>",
                           [("One", ["text One", "late"]), ("Two", ["text Two"])])
    }

    @Test("a title in the epigraph of a body is read, as it was not")
    func titleInTheEpigraph() throws {
        try expectChapters("<body><epigraph><poem>\(title("Song"))<stanza><v>verse</v></stanza></poem></epigraph>\(chapter("One"))</body>",
                           [("One", ["Song", "verse", "text One"])])
    }

    @Test("a date of a poem, a letter or an epigraph is a paragraph in its place")
    func dates() throws {
        try expectRead(
            "<section>\(title("One"))<epigraph><p>EPI</p><date>1820</date></epigraph><poem><stanza><v>verse</v></stanza><text-author>poet</text-author>" +
                "<date value=\"1831-01-01\">1831</date></poem><cite><p>letter</p><date>5 May</date></cite><p>end</p></section>",
            ["One: EPI | 1820 | verse | poet | 1831 | letter | 5 May | end (2)"]
        )
        try expectRead("<section>\(title("One"))<p>x</p><date><p>1831</p></date></section>", ["One: x | 1831"], "a <p> in it is read already")
        try expectRead("<section><title><p>On <date>a day</date></p></title><p>on <date>5 May</date> then</p></section>", ["On a day: on 5 May then"], "in a text it is that text")
    }

    @Test("every body's epigraph and pictures open its first chapter")
    func everyBody() throws {
        func body(_ n: Int, _ name: String) -> String {
            "<body\(name)><image href=\"p\(n)\"/><title><p>B\(n)</p></title><epigraph><p>e\(n)</p></epigraph><section>\(title("Map \(n)"))</section>\(chapter("One \(n)"))\(chapter("Two \(n)"))</body>"
        }
        let chapters = try document(body(1, "") + body(2, " name=\"notes\"")).chapters
        #expect(chapters.map(\.paragraphs) == [["e1", "Map 1", "text One 1"], ["text Two 1"], ["e2", "text One 2"], ["text Two 2"]])
        #expect(chapters.map(\.epigraphCount) == [1, 0, 1, 0])
        #expect(chapters.map(\.imageRefs) == [[Fb2ImageRef(anchor: 0, id: "p1")], [], [Fb2ImageRef(anchor: 0, id: "p2")], []])
        try expectRead(image("p"), ["Chapter 1: [p]"])
    }

    @Test("a poem's epigraph stays in the poem")
    func poemsEpigraph() throws {
        try expectRead("<section>\(title("One"))<p>before</p><poem>\(title("Poem"))\(epigraph)<stanza><v>verse</v></stanza></poem></section>",
                       ["One: before | Poem | EPI | AUTH | verse"])
        try expectRead("<section>\(title("One"))<poem>\(epigraph)<stanza><v>verse</v></stanza></poem></section>",
                       ["One: EPI | AUTH | verse"], "even when the section begins with it")
        try expectRead("<section>\(title("One"))<epigraph><poem><stanza><v>verse</v></stanza><epigraph><p>EPI</p></epigraph></poem></epigraph><p>text</p></section>",
                       ["One: verse | EPI | text (2)"])
    }

    @Test("text in no paragraph is one, up to the next block")
    func looseText() throws {
        try expectRead(
            "<section>\(title("One")) a <emphasis>b</emphasis> c<p>p</p>d\(image("pic"))e<poem><stanza><v>verse</v></stanza></poem>" +
                "<table><tr><td>r</td></tr>f</table></section><section>g</section>" + chapter("Two"),
            ["One: a b c | p | d | [pic] | e | verse | r | f", "Two: g | text Two"]
        )
        try expectRead("<section>\(title("One"))<p>x</p><table><tr><td>r</td>f<td>s</td></tr></table></section>", ["One: x | r | f | s"])
        try expectRead("<epigraph>q<p>EPI</p></epigraph>" + chapter("One"), ["One: q | EPI | text One (2)"])
    }

    @Test("a paragraph in an author's line is read once, with what stands around it")
    func paragraphInAnAuthorsLine() throws {
        try expectRead("<section>\(title("One"))<epigraph><p>EPI</p><text-author><p>AUTH</p></text-author></epigraph><p>text</p></section>", ["One: EPI | AUTH | text (2)"])
        try expectRead("<section>\(title("One"))<p>x</p><cite><text-author>by <p>AUTH</p> esq</text-author></cite></section>", ["One: x | by | AUTH | esq"])
        try expectRead("<section>\(title("One"))<p>a<p>b</p></p></section>", ["One: a | b"])
    }

    @Test("a title of several paragraphs is their texts in a row")
    func titleOfSeveralParagraphs() throws {
        try expectRead("<section><title><p>One</p><p>Two </p>\n<p>Three</p></title><p>x</p></section>", ["OneTwo \nThree: x"])
    }

    @Test("loose text and dates count against the text budget")
    func looseTextCounts() throws {
        let a = String(repeating: "a", count: 50)
        for text in [a, "<poem><date>\(a)</date></poem>"] {
            #expect(throws: BookTooLargeException.self) { try document("<body><section>\(text)</section></body>", maxBytes: 98) }
        }
    }

    /// Swift only: the walks Kotlin makes over the open sections and the waiting passages, at a size where
    /// a walk per event or per chapter would take minutes.
    @Test("thousands of plates, open sections and wrappers are read in a moment")
    func manyOfEach() throws {
        let clock = ContinuousClock()
        func x(_ s: String, _ n: Int) -> String { String(repeating: s, count: n) }
        for (name, body, chapters) in [
            ("plates", x("<section>\(title("P"))\(image("p"))</section>", 20_000) + chapter("One"), 1),
            ("deep", x("<section>\(image("p"))", 1_000) + x(chapter("One"), 5_000) + x("</section>", 1_000), 5_000),
            ("deep text", x("<section>", 1_000) + x("<section>\(image("p"))</section>x", 5_000) + "<p>x</p>" + x("</section>", 1_000), 1),
            ("late text", "<section>" + x("\(image("p"))\(chapter("One"))", 10_000) + "<p>x</p></section>", 10_001),
        ] {
            var read = 0
            let time = try clock.measure { read = try document("<body>\(body)</body>").chapters.count }
            #expect(read == chapters, "\(name)")
            #expect(time < .seconds(10), "\(name): \(time)")
        }
    }
}

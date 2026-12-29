import Foundation
import Testing
@testable import MirrolitCore

/// A port of `Fb2DocumentBuilderTest.kt`, case by case (Kotlin test name as the display name).
@Suite struct Fb2DocumentBuilderTests {

    private func start(_ name: String, href: String? = nil, id: String? = nil) -> Fb2Event { .start(name: name, href: href, id: id) }
    private func text(_ t: String) -> Fb2Event { .text(t) }
    private func end(_ name: String) -> Fb2Event { .end(name: name) }

    /// Kotlin's default budgets are fractions of the heap; these are the defaults' stand-in.
    private func builder(
        maxBytes: Int64 = 100_000_000,
        maxBinaryBytes: Int64 = 100_000_000,
        writeBinary: @escaping (String, Data, Bool) -> String? = { _, _, _ in nil }
    ) -> Fb2DocumentBuilder {
        Fb2DocumentBuilder(maxBytes: maxBytes, maxBinaryBytes: maxBinaryBytes, writeBinary: writeBinary)
    }

    private func build(_ events: [Fb2Event]) throws -> Fb2Document {
        let b = builder()
        for e in events { try b.accept(e) }
        return b.finish()
    }

    /// Wraps a single leaf-section body: <body><section><title>T</title> ...content... </section></body>
    private func section(_ title: String, _ content: Fb2Event...) -> [Fb2Event] {
        [start("body"), start("section"), start("title"), start("p"), text(title), end("p"), end("title")] +
            content + [end("section"), end("body")]
    }

    /// Kotlin's `chapters[0]`, as a test failure (not a crash) when there is no chapter.
    private func ch0(_ doc: Fb2Document) throws -> Fb2ChapterData { try #require(doc.chapters.first) }

    private func repeated(_ s: String, _ n: Int) -> String { String(repeating: s, count: n) }

    @Test("p4_longParagraphIsKept")
    func p4_longParagraphIsKept() throws {
        let long = repeated("x", 6000)
        let doc = try build(section("Ch", start("p"), text(long), end("p")))
        #expect(doc.chapters.count == 1)
        #expect((try ch0(doc)).paragraphs.contains { $0.utf16Length == 6000 })
    }

    @Test("p5_verseLinesBecomeSeparateParagraphs")
    func p5_verseLinesBecomeSeparateParagraphs() throws {
        let doc = try build(section("Poem",
            start("poem"), start("stanza"),
            start("v"), text("Line one"), end("v"),
            start("v"), text("Line two"), end("v"),
            end("stanza"), end("poem")))
        #expect(scalarsEqual((try ch0(doc)).paragraphs, ["Line one", "Line two"]))
    }

    @Test("p5_subtitleBecomesParagraph")
    func p5_subtitleBecomesParagraph() throws {
        let doc = try build(section("Ch",
            start("subtitle"), text("A subtitle"), end("subtitle"),
            start("p"), text("Body"), end("p")))
        #expect(scalarsEqual((try ch0(doc)).paragraphs, ["A subtitle", "Body"]))
    }

    @Test("p5_citeContentBecomesMainParagraphs")
    func p5_citeContentBecomesMainParagraphs() throws {
        let doc = try build(section("Ch",
            start("cite"), start("p"), text("Quoted line"), end("p"), end("cite"),
            start("p"), text("Body"), end("p")))
        #expect(scalarsEqual((try ch0(doc)).paragraphs, ["Quoted line", "Body"]))
        #expect((try ch0(doc)).epigraphCount == 0)
    }

    @Test("nestedSections_leafBecomesChapterWithAncestorPrefix")
    func nestedSections_leafBecomesChapterWithAncestorPrefix() throws {
        let doc = try build([
            start("body"),
            start("section"), start("title"), text("Part One"), end("title"),
            start("section"), start("title"), text("Ch 1"), end("title"),
            start("p"), text("Prose"), end("p"),
            end("section"),
            end("section"),
            end("body"),
        ])
        #expect(doc.chapters.count == 1)
        #expect(scalarsEqual((try ch0(doc)).title, "Part One · Ch 1"))
        #expect(scalarsEqual((try ch0(doc)).paragraphs, ["Prose"]))
    }

    @Test("preambleEpigraph_prependedToFirstChapter")
    func preambleEpigraph_prependedToFirstChapter() throws {
        let doc = try build([
            start("body"),
            start("epigraph"), start("p"), text("An epigraph"), end("p"), end("epigraph"),
            start("section"), start("title"), text("Ch 1"), end("title"),
            start("p"), text("Prose"), end("p"),
            end("section"),
            end("body"),
        ])
        #expect(scalarsEqual((try ch0(doc)).paragraphs, ["An epigraph", "Prose"]))
    }

    // PRS-019: the body-level epigraph opens the book, its author line kept, and it is counted in
    // epigraphCount (not yet rendered differently); the first section's own epigraph follows it,
    // then the section's text.
    @Test("preambleAndSectionEpigraph_preambleFirst_authorsKept_bothCountedInEpigraphCount")
    func preambleAndSectionEpigraph_preambleFirst_authorsKept_bothCountedInEpigraphCount() throws {
        let doc = try build([
            start("body"),
            start("epigraph"), start("p"), text("An old saying"), end("p"),
            start("text-author"), text("Folk wisdom"), end("text-author"), end("epigraph"),
            start("section"), start("title"), text("Ch 1"), end("title"),
            start("epigraph"), start("p"), text("Section epigraph"), end("p"),
            start("text-author"), text("Section author"), end("text-author"), end("epigraph"),
            start("p"), text("Prose"), end("p"),
            end("section"),
            end("body"),
        ])
        let ch = (try ch0(doc))
        #expect(scalarsEqual(ch.paragraphs, ["An old saying", "Folk wisdom", "Section epigraph", "Section author", "Prose"]))
        #expect(ch.epigraphCount == 4)
    }

    @Test("preambleEpigraphOnly_authorKept_countedInEpigraphCount")
    func preambleEpigraphOnly_authorKept_countedInEpigraphCount() throws {
        let doc = try build([
            start("body"),
            start("epigraph"), start("p"), text("An old saying"), end("p"),
            start("text-author"), text("Folk wisdom"), end("text-author"), end("epigraph"),
            start("section"), start("title"), text("Ch 1"), end("title"),
            start("p"), text("Prose"), end("p"),
            end("section"),
            end("body"),
        ])
        #expect(scalarsEqual((try ch0(doc)).paragraphs, ["An old saying", "Folk wisdom", "Prose"]))
        #expect((try ch0(doc)).epigraphCount == 2)
    }

    @Test("preambleAndSectionEpigraph_imageStaysOnItsBodyParagraph")
    func preambleAndSectionEpigraph_imageStaysOnItsBodyParagraph() throws {
        let b = builder(writeBinary: { id, _, _ in "saved:\(id)" })
        for e in [
            start("body"),
            start("epigraph"), start("p"), text("An old saying"), end("p"),
            start("text-author"), text("Folk wisdom"), end("text-author"), end("epigraph"),
            start("section"), start("title"), text("Ch 1"), end("title"),
            start("epigraph"), start("p"), text("Section epigraph"), end("p"), end("epigraph"),
            start("p"), text("Before"), end("p"),
            start("image", href: "img1"), end("image"),
            start("p"), text("After"), end("p"),
            end("section"),
            end("body"),
            start("binary", id: "img1"), text("aGVsbG8="), end("binary"),
        ] { try b.accept(e) }
        let ch = try ch0(b.finish())
        try #require(ch.imageRefs.count == 1)
        let ref = ch.imageRefs[0]
        #expect(scalarsEqual(ref.id, "img1"))
        #expect(scalarsEqual(ch.paragraphs[ref.anchor], "After"), "image renders right before \"After\"")
    }

    @Test("sectionEpigraph_goesToEpigraphParagraphsFirst")
    func sectionEpigraph_goesToEpigraphParagraphsFirst() throws {
        let doc = try build(section("Ch",
            start("epigraph"),
            start("p"), text("Epi line"), end("p"),
            start("text-author"), text("Author"), end("text-author"),
            end("epigraph"),
            start("p"), text("Body"), end("p")))
        let ch = (try ch0(doc))
        #expect(scalarsEqual(ch.paragraphs, ["Epi line", "Author", "Body"]))
        #expect(ch.epigraphCount == 2)
    }

    private final class Written {
        var calls: [(id: String, bytes: Data, isCover: Bool)] = []
    }

    @Test("inlineImage_anchorAndBinaryCaptured")
    func inlineImage_anchorAndBinaryCaptured() throws {
        // The builder decodes and hands off each <binary>'s bytes as soon as it is parsed (so the
        // raw base64 is never retained for the whole book); "aGVsbG8=" decodes to "hello".
        let written = Written()
        let b = builder(writeBinary: { id, bytes, isCover in written.calls.append((id, bytes, isCover)); return "saved:\(id)" })
        for e in [
            start("body"),
            start("section"), start("title"), text("Ch"), end("title"),
            start("p"), text("Before"), end("p"),
            start("image", href: "img1"), end("image"),
            start("p"), text("After"), end("p"),
            end("section"),
            end("body"),
            start("binary", id: "img1"), text("aGVsbG8="), end("binary"),
        ] { try b.accept(e) }
        let doc = b.finish()
        let ch = (try ch0(doc))
        // anchor is after the first body paragraph (index 1), no epigraph/preamble shift
        #expect(ch.imageRefs == [Fb2ImageRef(anchor: 1, id: "img1")])
        #expect(doc.binaries["img1"].map { scalarsEqual($0, "saved:img1") } == true)
        #expect(written.calls.count == 1)
        #expect(written.calls.first.map { scalarsEqual($0.id, "img1") } == true)
        #expect(written.calls.first?.bytes == Data("hello".utf8))
        #expect(written.calls.first?.isCover == false) // not the cover
    }

    @Test("cover_binaryIdCapturedAndStored")
    func cover_binaryIdCapturedAndStored() throws {
        // "Y292ZXI=" decodes to "cover".
        let written = Written()
        let b = builder(writeBinary: { id, bytes, isCover in written.calls.append((id, bytes, isCover)); return "cover:\(id)" })
        for e in [
            start("coverpage"), start("image", href: "cover.jpg"), end("image"), end("coverpage"),
            start("body"), start("section"), start("title"), text("Ch"), end("title"),
            start("p"), text("Prose"), end("p"), end("section"), end("body"),
            start("binary", id: "cover.jpg"), text("Y292ZXI="), end("binary"),
        ] { try b.accept(e) }
        let doc = b.finish()
        #expect(doc.coverBinaryId.map { scalarsEqual($0, "cover.jpg") } == true)
        #expect(doc.coverPath.map { scalarsEqual($0, "cover:cover.jpg") } == true)
        #expect(doc.binaries.isEmpty, "not referenced inline, so it never lands in the image map")
        #expect(written.calls.count == 1)
        #expect(written.calls.first?.isCover == true) // is the cover
        #expect(written.calls.first?.bytes == Data("cover".utf8))
    }

    @Test("coverAlsoReferencedInline_bothWritersCalled_chapterImagePointsAtTheInlinePath")
    func coverAlsoReferencedInline_bothWritersCalled_chapterImagePointsAtTheInlinePath() throws {
        // Item 2: when the cover's binary id is ALSO referenced by an <image> inside a section, the
        // old (pre-refactor) code wrote both the cover file and the inline image file, and the
        // chapter's image pointed at the inline file, not the cover. A single writeBinary call keyed
        // only by id can't produce two different saved paths for one id, so both writers must run.
        let written = Written()
        let b = builder(writeBinary: { id, bytes, isCover in
            written.calls.append((id, bytes, isCover))
            return isCover ? "cover:\(id)" : "image:\(id)"
        })
        for e in [
            start("coverpage"), start("image", href: "shared.jpg"), end("image"), end("coverpage"),
            start("body"),
            start("section"), start("title"), text("Ch"), end("title"),
            start("p"), text("Before"), end("p"),
            start("image", href: "shared.jpg"), end("image"),
            start("p"), text("After"), end("p"),
            end("section"), end("body"),
            start("binary", id: "shared.jpg"), text("Y292ZXI="), end("binary"),
        ] { try b.accept(e) }
        let doc = b.finish()
        #expect(written.calls.count == 2)
        #expect(written.calls.contains { $0.isCover })
        #expect(written.calls.contains { !$0.isCover })
        #expect(doc.coverPath.map { scalarsEqual($0, "cover:shared.jpg") } == true)
        #expect(doc.binaries["shared.jpg"].map { scalarsEqual($0, "image:shared.jpg") } == true)
        #expect((try ch0(doc)).imageRefs == [Fb2ImageRef(anchor: 1, id: "shared.jpg")])
    }

    @Test("unreferencedBinaryLargerThanTheTextBudget_stillOpens")
    func unreferencedBinaryLargerThanTheTextBudget_stillOpens() throws {
        // Item 1 regression: a <binary> that is neither the cover nor referenced by any <image>
        // left currentBinaryId null, so its base64 fell through onText's default path -- dropped,
        // but still counted into totalBytes, refusing books whose unused/unreferenced binaries (or
        // images referenced outside any section: body-level, annotation, src-title-info coverpage)
        // were larger than the text budget.
        let b = builder(maxBytes: 10, maxBinaryBytes: 1_000_000)
        let events = [
            start("body"), start("section"), start("title"), text("Ch"), end("title"),
            start("p"), text("Hi"), end("p"),
            end("section"), end("body"),
            start("binary", id: "unused.jpg"), text(repeated("x", 1000)), end("binary"),
        ]
        let doc: Fb2Document
        do {
            for e in events { try b.accept(e) }
            doc = b.finish()
        } catch is BookTooLargeException {
            Issue.record("an unreferenced binary must not count against the text budget")
            return
        }
        #expect(doc.chapters.count == 1)
    }

    @Test("metadata_titleAuthorAnnotation")
    func metadata_titleAuthorAnnotation() throws {
        let doc = try build([
            start("description"),
            start("title-info"),
            start("book-title"), text("My Book"), end("book-title"),
            start("author"),
            start("first-name"), text("Jane"), end("first-name"),
            start("last-name"), text("Doe"), end("last-name"),
            end("author"),
            start("annotation"), start("p"), text("A summary."), end("p"), end("annotation"),
            end("title-info"),
            end("description"),
        ] + section("Ch", start("p"), text("Prose"), end("p")))
        #expect(scalarsEqual(doc.title, "My Book"))
        #expect(scalarsEqual(doc.author, "Jane Doe"))
        #expect(doc.annotation.kotlinContains("A summary."))
    }

    @Test("emptyInput_producesNoChapters")
    func emptyInput_producesNoChapters() throws {
        let doc = try build([start("body"), end("body")])
        #expect(doc.chapters.isEmpty)
    }

    @Test("wrappedTitle_singleP_setsTitleWithoutDuplicateParagraph")
    func wrappedTitle_singleP_setsTitleWithoutDuplicateParagraph() throws {
        let doc = try build([
            start("body"), start("section"),
            start("title"), start("p"), text("Chapter 1"), end("p"), end("title"),
            start("p"), text("Prose"), end("p"),
            end("section"), end("body"),
        ])
        #expect(scalarsEqual((try ch0(doc)).title, "Chapter 1"))
        #expect(scalarsEqual((try ch0(doc)).paragraphs, ["Prose"])) // title NOT duplicated into body
    }

    @Test("epigraphTitleDoesNotClobberSectionTitle")
    func epigraphTitleDoesNotClobberSectionTitle() throws {
        let doc = try build([
            start("body"), start("section"),
            start("title"), start("p"), text("Real Title"), end("p"), end("title"),
            start("epigraph"),
            start("title"), start("p"), text("Epigraph Heading"), end("p"), end("title"),
            start("p"), text("Epi line"), end("p"),
            end("epigraph"),
            start("p"), text("Body"), end("p"),
            end("section"), end("body"),
        ])
        #expect(scalarsEqual((try ch0(doc)).title, "Real Title"))                              // section title NOT clobbered
        #expect((try ch0(doc)).paragraphs.contains { scalarsEqual($0, "Epigraph Heading") })  // epigraph title kept as epigraph para
        #expect((try ch0(doc)).paragraphs.last.map { scalarsEqual($0, "Body") } == true)
    }

    @Test("wrappedTitle_multiP_capturedNotEmittedAsParagraphs")
    func wrappedTitle_multiP_capturedNotEmittedAsParagraphs() throws {
        let doc = try build([
            start("body"), start("section"),
            start("title"),
            start("p"), text("Book One"), end("p"),
            start("p"), text("The Journey"), end("p"),
            end("title"),
            start("p"), text("Prose"), end("p"),
            end("section"), end("body"),
        ])
        #expect(scalarsEqual((try ch0(doc)).paragraphs, ["Prose"])) // no spurious title paragraphs
        #expect((try ch0(doc)).title.kotlinContains("Book One"))
        #expect((try ch0(doc)).title.kotlinContains("The Journey"))
    }

    // ── Very large books (OOM guard) ──────────────────────────────────────────────────────────

    @Test("singleHugeParagraph_overBudget_throwsWithoutBuildingTheWholeString")
    func singleHugeParagraph_overBudget_throwsWithoutBuildingTheWholeString() throws {
        // Whether a parser hands one gigantic <p> over whole (KXmlParser buffers a whole text node)
        // or in pieces, the running total across the whole book catches it -- shown here with many
        // small Text events, so no single one looks large on its own.
        let b = builder(maxBytes: 1000)
        let events = [start("body"), start("section"), start("title"), start("p"), text("Ch"), end("p"), end("title"), start("p")] +
            Array(repeating: text(repeated("x", 100)), count: 50) + [end("p"), end("section"), end("body")]
        #expect(throws: BookTooLargeException.self) {
            for e in events { try b.accept(e) }
        }
    }

    @Test("manyModestParagraphs_togetherOverBudget_throws")
    func manyModestParagraphs_togetherOverBudget_throws() throws {
        // Each paragraph alone is tiny; summed across the whole book they exceed the budget -- the
        // budget is per book, not per paragraph, so many medium paragraphs can't add up to an OOM.
        let b = builder(maxBytes: 1000)
        let paragraphs = (1...50).flatMap { _ in [start("p"), text(repeated("y", 50)), end("p")] }
        let events = [start("body"), start("section"), start("title"), start("p"), text("Ch"), end("p"), end("title")] +
            paragraphs + [end("section"), end("body")]
        #expect(throws: BookTooLargeException.self) {
            for e in events { try b.accept(e) }
        }
    }

    @Test("budgetIsCountedInBytes_aCharIsTwoBytesInMemory")
    func budgetIsCountedInBytes_aCharIsTwoBytesInMemory() throws {
        // The budget is a heap fraction in bytes (effectiveMaxDecompressed); text is held as UTF-16,
        // two bytes per char, so 600 chars (1200 bytes) exceed a 1000-byte budget.
        let b = builder(maxBytes: 1000)
        let events = [start("body"), start("section"), start("p"), text(repeated("z", 600)), end("p"), end("section"), end("body")]
        #expect(throws: BookTooLargeException.self) {
            for e in events { try b.accept(e) }
        }
    }

    @Test("normalSizedBook_wellUnderBudget_stillParses")
    func normalSizedBook_wellUnderBudget_stillParses() throws {
        // An explicit, generous budget is exercised directly (rather than the default-constructed
        // `build()` helper) to prove normal content is unaffected by the new accounting.
        let b = builder(maxBytes: 1_000_000)
        for e in section("Ch", start("p"), text("Ordinary prose."), end("p")) { try b.accept(e) }
        let result = b.finish()
        #expect(scalarsEqual((try ch0(result)).paragraphs, ["Ordinary prose."]))
    }

    // ── <binary> images bounded separately from the text budget ──────────────────────────────

    @Test("imagesTotalingMoreThanTheTextBudget_eachUnderThePerBinaryLimit_open")
    func imagesTotalingMoreThanTheTextBudget_eachUnderThePerBinaryLimit_open() throws {
        // Two images, each comfortably under the per-binary cap. Their base64 text (8 bytes *2 =
        // 16 bytes each, 32 total) would bust a 10-byte text budget if it counted there -- it must
        // not: binaries have their own, separate cap.
        let b = builder(maxBytes: 10, maxBinaryBytes: 1_000_000, writeBinary: { id, _, _ in "saved:\(id)" })
        for e in [
            start("body"),
            start("section"), start("title"), text("Ch"), end("title"),
            start("p"), text("Hi"), end("p"),
            start("image", href: "img1"), end("image"),
            start("image", href: "img2"), end("image"),
            end("section"), end("body"),
            start("binary", id: "img1"), text("aGVsbG8="), end("binary"),
            start("binary", id: "img2"), text("aGVsbG8="), end("binary"),
        ] { try b.accept(e) }
        let doc = b.finish()
        #expect(doc.chapters.count == 1)
        #expect(doc.binaries == ["img1": "saved:img1", "img2": "saved:img2"])
    }

    @Test("aSingleBinaryOverThePerBinaryLimit_throws")
    func aSingleBinaryOverThePerBinaryLimit_throws() throws {
        // "aGVsbG8=" is 8 chars = 16 bytes in memory, over a 10-byte per-binary cap -- this is the
        // guard for KXmlParser handing the whole binary text node over as one in-memory event.
        let b = builder(maxBytes: 1_000_000, maxBinaryBytes: 10)
        let events = [
            start("body"), start("section"), start("title"), text("Ch"), end("title"),
            start("image", href: "img1"), end("image"),
            end("section"), end("body"),
            start("binary", id: "img1"), text("aGVsbG8="), end("binary"),
        ]
        #expect(throws: BookTooLargeException.self) {
            for e in events { try b.accept(e) }
        }
    }

    @Test("anUnwantedBinaryOverThePerBinaryLimit_throws")
    func anUnwantedBinaryOverThePerBinaryLimit_throws() throws {
        // The per-binary cap applies to EVERY <binary>, wanted or not: an unreferenced binary's
        // base64 text node still lands in memory (KXmlParser hands it over whole) before it is
        // dropped, so it must be bounded too -- even when it is far under the text budget.
        let b = builder(maxBytes: 1_000_000, maxBinaryBytes: 10)
        let events = [
            start("body"), start("section"), start("title"), text("Ch"), end("title"),
            start("p"), text("Hi"), end("p"),
            end("section"), end("body"),
            start("binary", id: "unused.jpg"), text("aGVsbG8="), end("binary"),
        ]
        #expect(throws: BookTooLargeException.self) {
            for e in events { try b.accept(e) }
        }
    }

    @Test("textOverItsOwnBudget_stillThrows_evenWithAnImagePresent")
    func textOverItsOwnBudget_stillThrows_evenWithAnImagePresent() throws {
        // A generous per-binary cap does not loosen the text budget -- they are independent.
        let b = builder(maxBytes: 10, maxBinaryBytes: 1_000_000)
        let events = [
            start("body"), start("section"), start("title"), text("Ch"), end("title"),
            start("p"), text("This paragraph text is definitely longer than ten bytes"), end("p"),
            start("image", href: "img1"), end("image"),
            end("section"), end("body"),
            start("binary", id: "img1"), text("aGVsbG8="), end("binary"),
        ]
        #expect(throws: BookTooLargeException.self) {
            for e in events { try b.accept(e) }
        }
    }

    // ── Swift-only: exactness the Kotlin suite takes for granted ─────────────────────────────

    @Test("binary ids match exactly: an NFD id is not the NFC image reference")
    func binaryIdsMatchExactly() throws {
        let written = Written()
        let b = builder(writeBinary: { id, bytes, isCover in written.calls.append((id, bytes, isCover)); return "saved:\(id)" })
        for e in [
            start("body"), start("section"), start("p"), text("Before"), end("p"),
            start("image", href: "caf\u{E9}"), end("image"),
            end("section"), end("body"),
            start("binary", id: "cafe\u{301}"), text("aGVsbG8="), end("binary"),
        ] { try b.accept(e) }
        let doc = b.finish()
        #expect(written.calls.isEmpty, "Kotlin's map lookup is by code units: the NFD binary is not wanted")
        #expect(doc.binaries.isEmpty)
    }

    @Test("the text budget counts UTF-16 units: a non-BMP character is two chars, four bytes")
    func budgetCountsUTF16Units() throws {
        // 250 x "𠀋" = 500 UTF-16 units = 1000 bytes: at the budget, not over; one more "a" is over.
        let atBudget = builder(maxBytes: 1000)
        try atBudget.accept(start("p"))
        try atBudget.accept(text(repeated("𠀋", 250)))
        let over = builder(maxBytes: 1000)
        try over.accept(start("p"))
        #expect(throws: BookTooLargeException.self) { try over.accept(text(repeated("𠀋", 250) + "a")) }
    }

    // ── Swift only (final review C4 and the audit after it) ──

    @Test("nested text leaves that each copy the whole buffer count against the budget (C4)")
    func nestedLeavesCountAgainstTheBudget() throws {
        // Nested <p> around 100 chars, with a letter after each </p>: each of them makes a copy of
        // the whole text (200 bytes and more). 500 bytes hold two copies; a third is over.
        func events(_ depth: Int) -> [Fb2Event] {
            [start("body"), start("section")] + Array(repeating: start("p"), count: depth) + [text(repeated("x", 100))] +
                (0..<depth).flatMap { _ in [end("p"), text("x")] } + [end("section"), end("body")]
        }
        let two = builder(maxBytes: 500)
        for e in events(2) { try two.accept(e) }
        let read = try ch0(two.finish()).paragraphs.map(\.count)
        #expect(read == [100, 101, 1])
        let three = builder(maxBytes: 500)
        #expect(throws: BookTooLargeException(message: "Book is too large to open safely.")) {
            for e in events(3) { try three.accept(e) }
        }
    }

    @Test("chapters inside many open sections are linear in their number (title prefix kept per depth)")
    func chapterPrefixLinear() throws {
        // n untitled sections open, then n leaf chapters inside them: the prefix was rebuilt from
        // all n open sections for every chapter.
        func run(_ n: Int) throws -> Duration {
            let leaf: [Fb2Event] = [start("section"), start("p"), text("a"), end("p"), end("section")]
            let events = [start("body")] + Array(repeating: start("section"), count: n) +
                Array(repeating: leaf, count: n).flatMap { $0 } + Array(repeating: end("section"), count: n) + [end("body")]
            let clock = ContinuousClock()
            return try (0..<3).map { _ in
                try clock.measure {
                    let b = builder()
                    for e in events { try b.accept(e) }
                    #expect(b.finish().chapters.count == n)
                }
            }.min()!
        }
        let small = try run(1_000), large = try run(4_000)
        // 4x the input: about 4x the time when linear, 16x when quadratic.
        #expect(large < small * 8, "1000: \(small), 4000: \(large)")
    }

    @Test("a titled ancestor prefixes every chapter below it, also after a sibling closes")
    func chapterPrefixAfterPops() throws {
        let doc = try build([
            start("body"),
            start("section"), start("title"), start("p"), text("Part I"), end("p"), end("title"),
            start("section"), start("title"), start("p"), text("One"), end("p"), end("title"), start("p"), text("a"), end("p"), end("section"),
            start("section"), start("title"), start("p"), text("Two"), end("p"), end("title"), start("p"), text("b"), end("p"), end("section"),
            end("section"),
            start("section"), start("title"), start("p"), text("Part II"), end("p"), end("title"),
            start("section"), start("p"), text("c"), end("p"), end("section"),
            end("section"),
            end("body"),
        ])
        #expect(scalarsEqual(doc.chapters.map(\.title), ["Part I · One", "Part I · Two", "Part II · Chapter 3"]))
    }
}

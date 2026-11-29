import Foundation
import Testing
@testable import MirrolitCore

/// Swift-only `Fb2Parser` cases no Kotlin test file covers: the empty document, the budget wiring
/// from `ParserEnvironment.memoryLimit`, deep nesting through the whole parser.
@Suite struct Fb2ParserTests {
    private let fm = FileManager.default

    private func bookFile(_ dir: URL, _ bytes: [UInt8]) throws -> URL {
        let f = dir.appendingPathComponent("b\(DispatchTime.now().uptimeNanoseconds).fb2")
        try Data(bytes).write(to: f)
        return f
    }

    private func filesUnder(_ env: ParserEnvironment) -> [String] {
        ["covers", "images"].flatMap { d in (try? fm.contentsOfDirectory(atPath: env.filesDir.appendingPathComponent(d).path)) ?? [] }
    }

    @Test("an empty or whitespace-only file is \"No chapters found in fb2 file\", as on Android")
    func emptyFile() async throws {
        try await withTempDir { dir in
            let env = try EpubFixtures.environment(dir)
            // KXmlParser reaches END_DOCUMENT for each (follow-up probe); Kotlin then throws its own message.
            for bytes: [UInt8] in [[], Array(" \n\t\n".utf8), [0, 0, 0], Array("<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<!-- nothing -->\n".utf8)] {
                let file = try bookFile(dir, bytes)
                await #expect(throws: IllegalStateException(message: "No chapters found in fb2 file"), "\(bytes)") {
                    try await Fb2Parser().parse(EpubFixtures.source(file), in: env)
                }
            }
        }
    }

    /// `memoryLimit` 1 600 000: the text budget is memory/4 = 400 000 bytes, the per-binary one
    /// memory/16 = 100 000 bytes. Each case is inside one budget and outside the other.
    private let memoryLimit: Int64 = 1_600_000

    @Test("the text budget is memory/4: 200 000 bytes of text open")
    func textBudgetWiring() async throws {
        try await withTempDir { dir in
            let env = try EpubFixtures.environment(dir, memoryLimit: memoryLimit)
            let text = String(repeating: "x", count: 100_000) // 200 000 bytes: over memory/16, under memory/4
            let file = try bookFile(dir, Array("<FictionBook><body><section><p>\(text)</p></section></body></FictionBook>".utf8))
            let book = try await Fb2Parser().parse(EpubFixtures.source(file), in: env)
            #expect(book.chapters.first?.paragraphs.first?.utf16Length == 100_000)
        }
    }

    @Test("the per-binary budget is memory/16: a 120 000-byte picture is too large and leaves no files")
    func binaryBudgetWiring() async throws {
        try await withTempDir { dir in
            let env = try EpubFixtures.environment(dir, memoryLimit: memoryLimit)
            let big = String(repeating: "A", count: 60_000) // 120 000 bytes: over memory/16, under memory/4
            let xml = """
                <FictionBook><description><title-info><coverpage><image l:href="#c"/></coverpage></title-info></description>
                <body><section><p>Hello</p><image l:href="#big"/></section></body>
                <binary id="c">Y292ZXI=</binary><binary id="big">\(big)</binary></FictionBook>
                """
            let file = try bookFile(dir, Array(xml.utf8))
            await #expect(throws: BookTooLargeException(message: "Book is too large to open safely.")) {
                try await Fb2Parser().parse(EpubFixtures.source(file), in: env)
            }
            #expect(filesUnder(env) == [], "the cover staged before the failure is rolled back")
        }
    }

    @Test("4 000 nested <p> through the whole parser end in a result, not a crash")
    func deepNesting() async throws {
        try await withTempDir { dir in
            let env = try EpubFixtures.environment(dir)
            // Within the depth cap (KXML_MAX_DEPTH: FictionBook, body, section and 4 000 p).
            let depth = 4_000
            let xml = "<FictionBook><body><section>" + String(repeating: "<p>", count: depth) + "deep" +
                String(repeating: "</p>", count: depth) + "</section></body></FictionBook>"
            let book = try await Fb2Parser().parse(EpubFixtures.source(try bookFile(dir, Array(xml.utf8))), in: env)
            // Kotlin's builder: the innermost </p> flushes "deep", the 3 999 outer ones flush the same text again.
            #expect(book.chapters.count == 1)
            #expect(book.chapters.first?.paragraphs.count == depth)
        }
    }

    // ── Final review C4, I3: memory and depth stay bounded ──

    @Test("nested text leaves that each copy one long text hit the text budget (C4)")
    func nestedLeavesCopyingTextThrow() async throws {
        try await withTempDir { dir in
            // The reviewer's 1 MB book: 2 000 open <p>, one 1 MB text, 2 000 </p>. Each </p> copied the
            // whole text: 1.3 GB. A text budget of 4 000 000 bytes (memory / 4) holds the text
            // (2 000 002 bytes) but not a second copy of it.
            let env = try EpubFixtures.environment(dir, memoryLimit: 16_000_000)
            let xml = "<FictionBook><body><section>" + String(repeating: "<p>", count: 2_000) + " " +
                String(repeating: "a", count: 1_000_000) + String(repeating: "</p>", count: 2_000) + "</section></body></FictionBook>"
            await #expect(throws: BookTooLargeException(message: "Book is too large to open safely.")) {
                try await Fb2Parser().parse(EpubFixtures.source(try bookFile(dir, Array(xml.utf8))), in: env)
            }
        }
    }

    @Test("elements nested deeper than 4 096 are an error, not unbounded memory (I3)")
    func depthCap() async throws {
        try await withTempDir { dir in
            let env = try EpubFixtures.environment(dir)
            // FictionBook, body and 4 094 sections: 4 096 open elements, the cap.
            func book(_ sections: Int) -> [UInt8] {
                Array(("<FictionBook><body>" + String(repeating: "<section>", count: sections) + "<p>x</p>" + String(repeating: "</section>", count: sections) + "</body></FictionBook>").utf8)
            }
            // At the cap the p is one element too many; one section fewer opens.
            let opened = try await Fb2Parser().parse(EpubFixtures.source(try bookFile(dir, book(4_093))), in: env)
            #expect(opened.chapters.count == 1)
            await #expect(throws: IllegalStateException(message: "FB2 elements are nested more than 4096 deep.")) {
                try await Fb2Parser().parse(EpubFixtures.source(try bookFile(dir, book(4_094))), in: env)
            }
            // The reviewer's 2 000 000 unclosed sections (548 MB before) stop at the cap.
            await #expect(throws: IllegalStateException(message: "FB2 elements are nested more than 4096 deep.")) {
                try await Fb2Parser().parse(EpubFixtures.source(try bookFile(dir, Array(("<FictionBook><body>" + String(repeating: "<section>", count: 2_000_000)).utf8))), in: env)
            }
        }
    }
}

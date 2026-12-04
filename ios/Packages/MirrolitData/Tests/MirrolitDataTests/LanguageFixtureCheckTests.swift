import Foundation
@testable import MirrolitCore
import NaturalLanguage
import Testing
@testable import MirrolitData

/// The book and paragraph language decisions with the real `NLLanguageDetector` (default
/// confidence) over the fixture books in `e2e/books` (read in place). The paragraph tables are
/// printed for the record; the decisions asserted are the ones certain by construction of the
/// fixtures (`e2e/books/build_fixtures.py`).
struct LanguageFixtureCheckTests {

    private static func parse(_ name: String) async throws -> Book {
        try await withTempDir { root in
            let environment = ParserEnvironment(
                filesDir: root.appendingPathComponent("files", isDirectory: true),
                cacheDir: root.appendingPathComponent("cache", isDirectory: true))
            try FileManager.default.createDirectory(at: environment.filesDir, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: environment.cacheDir, withIntermediateDirectories: true)
            let parse = ParseBookUseCase(
                parsers: ParseBookUseCase.standardParsers(crashReporter: .none), environment: environment, crashReporter: .none)
            let file = repoRoot.appendingPathComponent("e2e/books").appendingPathComponent(name)
            switch try await parse(BookSource(file: file, fileName: name, key: name)) {
            case .success(let book): return book
            case .error(let message): throw FixtureError(message: "\(name): \(message)")
            }
        }
    }

    private struct FixtureError: Error { let message: String }

    /// Each fixture whose language its build script states, and the detection that language means.
    static let books: [(name: String, expected: SourceDetection)] = [
        ("en-novel.epub", .supported(.english)),
        ("mixed-lang.epub", .supported(.english)),
        ("english-with-french.epub", .supported(.english)),
        ("ru-book.epub", .supported(.russian)),
        ("de-book.epub", .supported(.german)),
        ("es-book.epub", .supported(.spanish)),
        ("ja-novel.epub", .supported(.japanese)),
        ("ja-poems.epub", .supported(.japanese)),
        ("zh-novel.epub", .supported(.chinese)),
        ("fi-book.epub", .unsupported("fi")),
        ("und-book.epub", .unknown),
    ]

    @Test("each fixture book is detected as the language it is written in", arguments: books.indices)
    func bookLanguage(_ index: Int) async throws {
        let (name, expected) = Self.books[index]
        let detected = await DetectBookLanguageUseCase(detector: NLLanguageDetector())(try await Self.parse(name))
        print("BOOK \(name): \(detected)")
        #expect(detected == expected, "\(name)")
    }

    /// Every paragraph of `name` through `ParagraphLanguage` (book = as detected, target = Russian),
    /// as rows "chapter.paragraph | first 40 | weighted length | the recognizer's top hypothesis | decision".
    private static func decisions(_ name: String) async throws -> [[Int]: ParagraphLanguage.Decision] {
        let book = try await parse(name)
        let detected = await DetectBookLanguageUseCase(detector: NLLanguageDetector())(book)
        #expect(detected == .supported(.english), "\(name)")
        let paragraphs = ParagraphLanguage(detector: NLLanguageDetector())
        var out: [[Int]: ParagraphLanguage.Decision] = [:]
        print("TABLE \(name) (detected \(detected))")
        for chapter in book.chapters {
            for (i, text) in chapter.paragraphs.enumerated() {
                let decision = await paragraphs.decide(text, book: .english, target: .russian)
                out[[chapter.index, i]] = decision
                let head = text.takeUTF16(40).replacingOccurrences(of: "|", with: "/")
                print("ROW \(name) | \(chapter.index).\(i) | \(head) | \(ParagraphLanguage.weightedLength(text.kotlinTrim())) | \(topHypothesis(text)) | \(decision) |")
            }
        }
        return out
    }

    /// The recognizer's top hypothesis for the sample `ParagraphLanguage` sends, for the table.
    private static func topHypothesis(_ text: String) -> String {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text.takeUTF16(1000))
        guard let top = recognizer.languageHypotheses(withMaximum: 1).first else { return "none" }
        return "\(top.key.rawValue) \(String(format: "%.3f", top.value))"
    }

    @Test("mixed-lang: each letter in its own language, the English narrative and the short Latin line the book's")
    func mixedLang() async throws {
        let d = try await Self.decisions("mixed-lang.epub")
        #expect(d[[0, 2]] == .other(.german))       // "Lieber Freund, …"
        #expect(d[[0, 4]] == .other(.french))       // "Mon cher ami, …"
        #expect(d[[0, 8]] == .keep("ru"))           // "Дорогой друг, …": already the target
        #expect(d[[0, 10]] == .other(.chinese))     // 27 characters, 75 weighted
        #expect(d[[0, 12]] == .other(.japanese))    // 31 characters, mostly kana
        #expect(d[[0, 14]] == .book)                // "Et sic finis.": short
        for i in [0, 1, 3, 5, 7, 9, 11, 13] { #expect(d[[0, i]] == .book, "English paragraph \(i)") }
        #expect(d.count == 15)
    }

    @Test("english-with-french: the French passage is French, every English paragraph the book's")
    func englishWithFrench() async throws {
        let d = try await Self.decisions("english-with-french.epub")
        // Chapter 1: the five river paragraphs, the French letter, two river paragraphs; chapter 2: five.
        #expect(d[[0, 5]] == .other(.french))
        for (key, decision) in d where key != [0, 5] { #expect(decision == .book, "\(key)") }
        #expect(d.count == 13)
    }
}

import Foundation
import Testing
@testable import MirrolitCore

/// A port of `domain/translator/SentencesTest.kt` (same names, same strings), plus the splitter cases
/// of the plan's Review Focus 4. Sentence boundaries come from Foundation, not `BreakIterator`: every
/// Kotlin string is pinned here with Android's expectation.
@Suite struct SentencesTests {

    private let english = Abbreviations.parse("# comment\n\nMr\nMrs\nNo #NUMERIC_ONLY#\n")

    /// A Moses list shipped with the Android app (`app/src/main/assets/bergamot/ssplit`), read in place.
    private func shippedList(_ language: Language) throws -> Abbreviations {
        let url = repoRoot.appendingPathComponent("app/src/main/assets/bergamot/ssplit/nonbreaking_prefix.\(language.code)")
        guard FileManager.default.fileExists(atPath: url.path) else { return .none }
        return Abbreviations.parse(try String(contentsOf: url, encoding: .utf8))
    }

    private func isHighSurrogate(_ unit: UInt16) -> Bool { (0xD800...0xDBFF).contains(unit) }
    private func isLowSurrogate(_ unit: UInt16) -> Bool { (0xDC00...0xDFFF).contains(unit) }

    // MARK: - SentencesTest.kt

    @Test("a long run without breaks is never cut inside a character outside the BMP")
    func astralRun() {
        // 𠀀 (U+20000) is two UTF-16 units; 401 units of them would put a cut mid-pair at 400.
        let text = "一" + String(repeating: "𠀀", count: 300)
        let pieces = Sentences.split(text, .chinese)
        #expect(scalarsEqual(pieces.joined(), text))
        #expect(pieces.count > 1)
        #expect(pieces.allSatisfy { !$0.isEmpty && !isLowSurrogate($0.utf16.first!) && !isHighSurrogate($0.utf16.last!) },
                "a piece starts or ends inside a surrogate pair")
        #expect(pieces.allSatisfy { $0.utf16.count <= Sentences.MAX_PIECE })
    }

    @Test("Japanese sentences split on the full stop")
    func japanese() {
        #expect(Sentences.split("一つ。二つ。", .japanese) == ["一つ。", "二つ。"])
    }

    @Test("a full stop after a known abbreviation does not end a sentence")
    func abbreviationHolds() {
        #expect(
            Sentences.split("Mrs. Long came in. Mr. Morris left.", .english, abbreviations: english)
                == ["Mrs. Long came in. ", "Mr. Morris left."]
        )
    }

    @Test("a number-only abbreviation holds only before a number")
    func numberOnly() {
        #expect(
            Sentences.split("Room No. 5 was empty. He answered No. Then he left.", .english, abbreviations: english)
                == ["Room No. 5 was empty. ", "He answered No. ", "Then he left."]
        )
    }

    @Test("the list format skips comments and blank lines")
    func listFormat() {
        #expect(english.always == ["Mr", "Mrs"])
        #expect(english.beforeNumber == ["No"])
    }

    /// A cut at the last space split "to take | possession" and the engine closed the first half with a full stop.
    @Test("an overlong sentence is cut at a semicolon or comma before any plain space")
    func clauseCut() {
        let sentence = "He came down on Monday in a chaise and four to see the place, and was so much delighted " +
            "with it that he agreed with Mr. Morris immediately; that he is to take possession before Michaelmas, " +
            "and some of his servants are to be in the house by the end of next week."
        let pieces = Sentences.split(sentence, .english, maxChars: 200, abbreviations: english)
        #expect(scalarsEqual(pieces.joined(), sentence))
        #expect(pieces.count > 1)
        #expect(pieces.dropLast().allSatisfy { $0.kotlinTrimEnd().unicodeScalars.last.map { [";", ","].contains($0) } == true },
                "\(pieces)")
    }

    /// Arabic clauses end in "؛" or "،", not ";" or "," — without them a long Arabic sentence was cut mid-clause.
    @Test("an overlong Arabic sentence is cut at its own comma")
    func arabicComma() {
        let sentence = "كان الرجل يمشي في الطريق الطويل نحو المدينة القديمة، " + "ثم توقف قليلا عند الباب الكبير ونظر حوله"
        let pieces = Sentences.split(sentence, .arabic, maxChars: 70)
        #expect(scalarsEqual(pieces.joined(), sentence))
        #expect(pieces.first?.kotlinTrimEnd().unicodeScalars.last == "،", "\(pieces)")
    }

    /// Verse and epigraphs keep their line breaks and indentation (`<pre>` text); Foundation's
    /// sentence enumeration breaks after every line feed, so each line is checked to go alone.
    @Test("line breaks and indentation survive translation in pieces")
    func verse() async throws {
        let verse = "Fury said to a mouse, That he met in the house,\n    \"Let us both go to law: I will prosecute you.\"\n\n  The end."
        let sent = Recorder()
        let out = try await Sentences.translateInPieces(verse, .english, .russian, english) { piece in
            sent.add(piece)
            return piece.uppercased()
        }
        #expect(scalarsEqual(out, verse.uppercased()))
        #expect(sent.all.allSatisfy { !$0.unicodeScalars.contains("\n") }, "\(sent.all)")
    }

    @Test("a long English paragraph needs splitting, a short one does not")
    func needsSplitting() {
        #expect(Sentences.needsSplitting(String(repeating: "a", count: Sentences.MAX_PIECE + 1), .english))
        #expect(!Sentences.needsSplitting("One. Two. Three.", .english))
    }

    @Test("pieces join with spaces, or without into Chinese and Japanese")
    func join() {
        #expect(Sentences.join(["Один.", " Два. "], .russian) == "Один. Два.")
        #expect(Sentences.join(["一。", "二。"], .japanese) == "一。二。")
    }

    // MARK: - Review Focus 4: text that breaks splitters

    @Test("a 50,000-unit run without a break is cut into whole pieces of at most 300, fast")
    func hugeRun() {
        let text = String(repeating: "a", count: 50_000)
        let clock = ContinuousClock()
        var pieces: [String] = []
        let elapsed = clock.measure { pieces = Sentences.split(text, .english) }
        #expect(pieces.allSatisfy { $0.utf16.count <= Sentences.MAX_PIECE })
        #expect(pieces.count == 167)
        #expect(scalarsEqual(pieces.joined(), text))
        #expect(elapsed < .seconds(1), "took \(elapsed)")
    }

    @Test("a character outside the BMP straddling index 300 goes whole into the next piece")
    func astralAtTheCut() {
        let text = String(repeating: "a", count: 299) + "𠀀" + String(repeating: "b", count: 100)
        let pieces = Sentences.split(text, .english)
        #expect(pieces == [String(repeating: "a", count: 299), "𠀀" + String(repeating: "b", count: 100)])
    }

    @Test("an empty or whitespace-only text has no pieces and comes back from translation as it was")
    func emptyAndBlank() async throws {
        for text in ["", "   ", " \t\u{3000} ", "\n\n", "  \r\n  "] {
            #expect(Sentences.split(text, .english).isEmpty, "\(text.debugDescription)")
            let sent = Recorder()
            let out = try await Sentences.translateInPieces(text, .english, .russian, english) { piece in
                sent.add(piece)
                return "X"
            }
            #expect(scalarsEqual(out, text), "\(text.debugDescription) -> \(out.debugDescription)")
            #expect(sent.all.isEmpty)
        }
    }

    @Test("every kind of line break comes back as it was")
    func lineBreaksKept() async throws {
        let text = "One.\r\nTwo.\rThree.\nFour.\r\n\r\nFive."
        let out = try await Sentences.translateInPieces(text, .english, .russian, english) { $0.uppercased() }
        #expect(scalarsEqual(out, "ONE.\r\nTWO.\rTHREE.\nFOUR.\r\n\r\nFIVE."), "\(out.debugDescription)")
    }

    @Test("a line with trailing spaces keeps them in its piece and loses them in translation")
    func trailingSpaces() async throws {
        #expect(Sentences.split("Hello there.   ", .english) == ["Hello there.   "])
        let out = try await Sentences.translateInPieces("  Hello there.   \nNext.", .english, .russian, english) { $0.uppercased() }
        #expect(scalarsEqual(out, "  HELLO THERE.\nNEXT."), "\(out.debugDescription)")
    }

    @Test("an abbreviation at the very end of the text holds")
    func abbreviationAtTheEnd() {
        #expect(Sentences.split("He left with Mr. Morris", .english, abbreviations: english) == ["He left with Mr. Morris"])
        #expect(Sentences.split("He left with Mr.", .english, abbreviations: english) == ["He left with Mr."])
    }

    @Test("a Russian \"т. е.\" holds with the shipped Russian list")
    func russianThatIs() throws {
        let russian = try shippedList(.russian)
        #expect(russian.always.contains("т") && russian.always.contains("е"))
        #expect(
            Sentences.split("Это был он, т. е. Иван Петрович. Потом он ушёл.", .russian, abbreviations: russian)
                == ["Это был он, т. е. Иван Петрович. ", "Потом он ушёл."]
        )
    }

    @Test("needsSplitting counts UTF-16 units")
    func needsSplittingUTF16() {
        // 151 characters, 302 UTF-16 units.
        #expect(Sentences.needsSplitting(String(repeating: "𠀀", count: 151), .english))
        #expect(!Sentences.needsSplitting(String(repeating: "𠀀", count: 150), .english))
    }

    @Test("Chinese and Japanese always need splitting, Korean only when long")
    func unspacedNeedsSplitting() {
        #expect(Sentences.needsSplitting("一つ。", .japanese))
        #expect(Sentences.needsSplitting("一。", .chinese))
        #expect(!Sentences.needsSplitting("하나.", .korean))
    }

    @Test("a break in the first half of the window is passed over for a weaker one in the second half")
    func breakInTheFirstHalf() {
        // maxChars 20: the comma (index 2) is before 10, so the cut goes after the space at 15.
        let pieces = Sentences.split("ab, cdefghijklm nopqrstuvwxyz0123", .english, maxChars: 20)
        #expect(pieces == ["ab, cdefghijklm ", "nopqrstuvwxyz0123"])
    }

    @Test("the fixture books' paragraphs split into whole pieces that put the paragraph back together")
    func fixtureParagraphs() throws {
        let books = try GoldenFiles.load(from: repoRoot.appendingPathComponent("golden", isDirectory: true))
            .filter { !$0.fails }
        var checked = 0, cut = 0
        for book in books {
            let prefix = book.file.unicodeScalars.count > 3 && Array(book.file.unicodeScalars)[2] == "-"
                ? String(book.file.prefix(2)) : ""
            let language = Language.fromCodeOrNull(prefix) ?? .english
            let abbreviations = try shippedList(language)
            let paragraphs = (book.chapters ?? []).flatMap(\.paragraphs).prefix(200)
            for paragraph in paragraphs {
                let pieces = Sentences.split(paragraph, language, abbreviations: abbreviations)
                #expect(pieces.allSatisfy { !$0.kotlinIsBlank && $0.utf16.count <= Sentences.MAX_PIECE },
                        "\(book.file): \(pieces)")
                #expect(Self.dropsOnlyWhitespace(paragraph, to: pieces.joined()), "\(book.file): \(paragraph.debugDescription)")
                checked += 1
                if pieces.count > 1 { cut += 1 }
            }
        }
        #expect(checked >= 800)
        #expect(cut >= 50, "\(cut) paragraphs in several pieces")
    }

    /// Whether `joined` is `original` with only Kotlin-whitespace characters left out (the blank
    /// pieces `split` drops), compared scalar by scalar.
    static func dropsOnlyWhitespace(_ original: String, to joined: String) -> Bool {
        var rest = joined.unicodeScalars.makeIterator()
        var want = rest.next()
        for scalar in original.unicodeScalars {
            if scalar == want {
                want = rest.next()
            } else if !scalar.isKotlinWhitespace {
                return false
            }
        }
        return want == nil
    }
}

/// The pieces a fake translator was given, in order.
private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var pieces: [String] = []
    func add(_ piece: String) { lock.withLock { pieces.append(piece) } }
    var all: [String] { lock.withLock { pieces } }
}

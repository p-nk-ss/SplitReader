import Foundation
import Testing
@testable import MirrolitCore

/// `normalizeWord` (SaveWordUseCase.kt:11-12, with Phase 4B "Differs from Android" 3). Every result
/// is compared on its scalars: Swift `==` is canonical equivalence.
@Suite struct NormalizeWordTests {

    private func expectNormalized(
        _ raw: String, _ expected: String, sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let actual = normalizeWord(raw)
        #expect(
            Array(actual.unicodeScalars) == Array(expected.unicodeScalars),
            "\(raw.debugDescription) → \(actual.debugDescription)",
            sourceLocation: sourceLocation
        )
    }

    @Test("punctuation at the edges goes, inner apostrophes and hyphens stay, the word is lower-cased")
    func kotlinCases() {
        expectNormalized("Run,", "run")
        expectNormalized(" ,. ", "")
        expectNormalized("«Hello!»", "hello")
        expectNormalized("don't", "don't")
        expectNormalized("well-known…", "well-known")
        expectNormalized("42nd", "42nd")
    }

    @Test("Kotlin's whitespace is trimmed; a zero-width space is stripped as a non-letter")
    func whitespaceEdges() {
        expectNormalized("\u{1C}Word", "word")
        expectNormalized("\u{200B}word", "word")
        expectNormalized("\u{A0}Run\u{2007}", "run")
    }

    @Test("lower-casing is Kotlin's lowercase(): locale-invariant, with a final sigma")
    func lowercasing() {
        expectNormalized("İSTANBUL", "i\u{307}stanbul")
        expectNormalized("ΟΔΟΣ", "οδος")
        #expect(normalizeWord("ΟΔΟΣ").unicodeScalars.last == "\u{03C2}")
    }

    @Test("a trailing combining mark stays with its letter (Differs 3)")
    func wholeCharactersAtTheEdges() {
        expectNormalized("cafe\u{301},", "cafe\u{301}")
        expectNormalized("नमस्ते", "नमस्ते")
    }

    @Test("a character outside the BMP at an edge is never a letter")
    func surrogatePairsAtTheEdges() {
        expectNormalized("😀word😀", "word")
        expectNormalized("\u{20000}", "")
    }
}

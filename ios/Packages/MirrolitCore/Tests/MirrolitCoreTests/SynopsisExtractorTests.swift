import Foundation
import Testing
@testable import MirrolitCore

/// Port of `SynopsisExtractorTest.kt`; the last two tests are Swift-only (Review Focus 1, and the
/// Jsoup `text()` rules that SwiftSoup does not share). Their expected values come from a run of the
/// Android code (see the task-3 report).
@Suite struct SynopsisExtractorTests {
    @Test("normalize returns null for null or blank")
    func normalizeReturnsNullForNullOrBlank() {
        #expect(SynopsisExtractor.normalize(nil) == nil)
        #expect(SynopsisExtractor.normalize("   ") == nil)
    }

    @Test("normalize strips html and collapses whitespace")
    func normalizeStripsHtmlAndCollapsesWhitespace() throws {
        let raw = "<p>The story   of  <b>Emma</b>.</p>"
        #expect(scalarsEqual(try #require(SynopsisExtractor.normalize(raw)), "The story of Emma."))
    }

    @Test("normalize clamps long text and appends ellipsis")
    func normalizeClampsLongTextAndAppendsEllipsis() throws {
        let result = try #require(SynopsisExtractor.normalize(String(repeating: "a", count: 400)))
        #expect(result.utf16Length == 281) // 280 content chars + 1 ellipsis char
        #expect(result.unicodeScalars.last == "…")
    }

    @Test("normalize strips trailing punctuation at the clamp boundary before ellipsis")
    func normalizeStripsTrailingPunctuationAtTheClampBoundary() throws {
        // 279 'a's then ',' as the 280th char -> after take(280) the comma is trailing
        // punctuation and must be stripped before the ellipsis is appended.
        let raw = String(repeating: "a", count: 279) + "," + String(repeating: "b", count: 50)
        let result = try #require(SynopsisExtractor.normalize(raw))
        #expect(scalarsEqual(result, String(repeating: "a", count: 279) + "…"))
    }

    @Test("build prefers description over paragraph")
    func buildPrefersDescriptionOverParagraph() throws {
        let result = SynopsisExtractor.build(
            description: "A real description here.",
            paragraphs: ["This is the opening paragraph of the book body."]
        )
        #expect(scalarsEqual(try #require(result), "A real description here."))
    }

    @Test("build falls back to first meaningful paragraph")
    func buildFallsBackToFirstMeaningfulParagraph() throws {
        let result = SynopsisExtractor.build(
            description: nil,
            paragraphs: ["Short.", "This opening paragraph is clearly long enough to qualify."]
        )
        #expect(scalarsEqual(try #require(result), "This opening paragraph is clearly long enough to qualify."))
    }

    @Test("build returns null when nothing qualifies")
    func buildReturnsNullWhenNothingQualifies() {
        #expect(SynopsisExtractor.build(description: nil, paragraphs: ["tiny", "also"]) == nil)
    }

    // ── Swift-only ──

    @Test func clampInsideASurrogatePairKeepsTheFirst279Units() throws {
        // Review Focus 1: units 280–281 are one emoji. Kotlin's take(280) keeps a lone high
        // surrogate; Swift cannot hold one, so takeUTF16 drops the half pair (279 units + "…").
        let raw = String(repeating: "a", count: 279) + "😀" + String(repeating: "b", count: 19)
        #expect(raw.utf16Length == 300)
        let result = try #require(SynopsisExtractor.normalize(raw))
        #expect(scalarsEqual(result, String(repeating: "a", count: 279) + "…"))
    }

    @Test func minimumParagraphLengthIsCountedInUTF16Units() throws {
        // 20 non-BMP characters are 40 UTF-16 units (Kotlin length 40) but 20 Swift Characters.
        let paragraph = String(repeating: "𠀋", count: 20)
        #expect(scalarsEqual(try #require(SynopsisExtractor.build(description: nil, paragraphs: [paragraph])), paragraph))
        #expect(SynopsisExtractor.build(description: nil, paragraphs: [String(repeating: "𠀋", count: 19) + "a"]) == nil)
    }

    @Test func normalizeFollowsJsoupTextRules() throws {
        // From a run of the Android SynopsisExtractor: NBSP is whitespace to Jsoup's text(), U+200B
        // and U+00AD are dropped, a block followed by inline text gets a space, U+3000 survives
        // text() and is then stripped by Kotlin trim().
        let raw = "\u{3000}<div>One</div>two\u{00A0}\u{00A0}th\u{200B}r\u{00AD}ee<p>four</p><span>five</span>\u{3000}"
        #expect(scalarsEqual(try #require(SynopsisExtractor.normalize(raw)), "One two three four five"))
    }
}

import Foundation

/// Builds the short "synopsis" teaser shown in the Library's Continue Reading hero.
///
/// Prefers a real book description; falls back to the opening paragraph of the body.
/// Strips any HTML, collapses whitespace, and clamps to a teaser length so it stays
/// a few lines at most.
public enum SynopsisExtractor {

    private static let MAX_LENGTH = 280
    private static let MIN_PARAGRAPH_LENGTH = 40

    /// Strips HTML and collapses whitespace, trims, and returns nil if blank.
    /// When the text exceeds `MAX_LENGTH` (UTF-16 units) it is clamped to `MAX_LENGTH`, any trailing
    /// `, . ; :` at the cut point is stripped, and an ellipsis is appended. A cut inside a surrogate
    /// pair drops the half pair (Kotlin keeps a lone surrogate; see `takeUTF16`).
    public static func normalize(_ raw: String?) -> String? {
        guard let raw, !raw.kotlinIsBlank else { return nil }
        // SwiftSoup throws where Jsoup would not (it never does for a String in practice); no text.
        guard let doc = try? JsoupCompat.parse(raw) else { return nil }
        let text = JsoupCompat.text(doc).collapseASCIIWhitespace().kotlinTrim()
        if text.kotlinIsBlank { return nil }
        return if text.utf16Length <= MAX_LENGTH {
            text
        } else {
            text.takeUTF16(MAX_LENGTH).kotlinTrimEnd().kotlinTrimEnd([",", ".", ";", ":"]) + "…"
        }
    }

    /// `description` if present, else the first meaningful body paragraph — normalized.
    public static func build(description: String?, paragraphs: [String]) -> String? {
        normalize(description)
            ?? normalize(paragraphs.first { $0.kotlinTrim().utf16Length >= MIN_PARAGRAPH_LENGTH })
    }
}

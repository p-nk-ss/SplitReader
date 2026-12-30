import Foundation

/// Builds the short "synopsis" teaser shown in the Library's Continue Reading hero.
///
/// Prefers a real book description; falls back to the opening paragraph of the body.
/// Strips any HTML, collapses whitespace, and clamps to a teaser length so it stays
/// a few lines at most.
public enum SynopsisExtractor {

    private static let MAX_LENGTH = 280
    private static let MIN_PARAGRAPH_LENGTH = 40

    /// How much of a long text is parsed first, in UTF-16 units.
    private static let FIRST_PART = 4096

    /// What a cut in the middle of a tag or an entity (33 characters at most) may leave wrong at the end.
    private static let CUT_MARGIN = 64

    /// The heaviest tree on this device, as the parsers have it.
    public static var defaultMaxWeight: Int64 {
        ParserEnvironment.defaultTreeLimit(physicalMemory: ProcessInfo.processInfo.physicalMemory)
    }

    /// Strips HTML and collapses whitespace, trims, and returns nil if blank.
    /// When the text exceeds `MAX_LENGTH` (UTF-16 units) it is clamped to `MAX_LENGTH`, any trailing
    /// `, . ; :` at the cut point is stripped, and an ellipsis is appended. A cut inside a surrogate
    /// pair drops the half pair (Kotlin keeps a lone surrogate; see `takeUTF16`).
    /// Nil too when finding the text would take a tree of more than `maxWeight` bytes: `raw` may be
    /// megabytes of markup that was escaped in the book, where nothing has weighed it.
    public static func normalize(_ raw: String?, maxWeight: Int64 = defaultMaxWeight) -> String? {
        guard let raw, !raw.kotlinIsBlank else { return nil }
        guard let text = openingText(raw, maxWeight) else { return nil }
        if text.kotlinIsBlank { return nil }
        return if text.utf16Length <= MAX_LENGTH {
            text
        } else {
            text.takeUTF16(MAX_LENGTH).kotlinTrimEnd().kotlinTrimEnd([",", ".", ";", ":"]) + "…"
        }
    }

    /// The text of `raw`, or of as much of its beginning as holds more than a synopsis shows: a part is
    /// parsed, then four times as much, until there is enough. A table is the one thing that can move
    /// later text before earlier, so a text with one is parsed whole. Nil when the next part's tree
    /// would weigh more than `maxWeight`. (A part never ends in half a surrogate pair: `takeUTF16`.)
    private static func openingText(_ raw: String, _ maxWeight: Int64) -> String? {
        let size = raw.utf16Length
        var length = FIRST_PART
        while true {
            let whole = length >= size
            let part = whole ? raw : raw.takeUTF16(length)
            if MarkupBudget.plus(MarkupBudget.markupWeight(part.utf8), ReopenedFormatting.weight(part, upTo: maxWeight)) > maxWeight { return nil }
            if whole || !part.kotlinContainsIgnoringCase("<table") {
                // SwiftSoup throws where Jsoup would not (it never does for a String in practice); no text.
                guard let doc = try? JsoupCompat.parse(part) else { return nil }
                let text = JsoupCompat.text(doc).collapseASCIIWhitespace().kotlinTrim()
                if whole || text.utf16Length > MAX_LENGTH + CUT_MARGIN { return text }
            }
            length = length > size / 4 ? size : length * 4
        }
    }

    /// `description` if present, else the first meaningful body paragraph — normalized.
    static func build(description: String?, paragraphs: [String], maxWeight: Int64 = defaultMaxWeight) -> String? {
        normalize(description, maxWeight: maxWeight)
            ?? normalize(paragraphs.first { $0.kotlinTrim().utf16Length >= MIN_PARAGRAPH_LENGTH }, maxWeight: maxWeight)
    }
}

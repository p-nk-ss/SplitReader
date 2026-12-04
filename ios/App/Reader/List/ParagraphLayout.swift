import MirrolitCore
import UIKit

/// What a paragraph's look depends on: the appearance, the palette it is drawn in, and the
/// hyphenation language of its column — the book's for an original, the target for a translation
/// (nil: none known, no language attribute).
struct ParagraphStyleInput: Equatable {
    var appearance: ReadingAppearance
    var palette: ReaderThemeKey
    var language: String?
}

/// Appearance → attributed string for one reader paragraph (Android `ReaderPane.kt:851-858`):
/// the reading font at `textSize` pt, an absolute line height of `textSize × lineHeight`, letter
/// spacing as kern in points (none at 0), the first-line indent on every paragraph, justify or the natural
/// alignment, the writing direction of the paragraph's own script, and — iOS only — hyphenation.
/// Paragraph spacing is not in the string: it is the gap under each paragraph's cell
/// (`bottomSpacing`), as Android's spacer after each paragraph. A translation has the original's
/// style in `ink2` (Android ReaderPane.kt:438-466, §3.3.4).
enum ParagraphLayout {
    /// Which column the text is drawn in: its colour.
    enum Ink {
        case original, translation
    }

    static func attributed(_ text: String, _ input: ParagraphStyleInput, ink: Ink = .original) -> NSAttributedString {
        let a = input.appearance
        let size = CGFloat(a.textSize)
        let font = a.font.uiFont(size: size)
        let lineHeight = size * CGFloat(a.lineHeight)

        let style = NSMutableParagraphStyle()
        // A fixed line height. TextKit 1 sets the baseline at (line height − descent): extra room
        // ends up above the glyphs, and the baseline offset below lifts them to the line's middle.
        // When the font's own line height is taller than the line (×1.2 with Literata, Lora,
        // Merriweather, EB Garamond, Fira Code), TextKit ignores a negative offset (measured:
        // −10, −4.3 and 0 give the same baseline), so the offset is 0 and the glyphs keep their
        // descent inside the line; their ink still stays within the paragraph (ParagraphLayoutTests).
        style.minimumLineHeight = lineHeight
        style.maximumLineHeight = lineHeight
        style.firstLineHeadIndent = CGFloat(a.textIndent)
        style.alignment = a.justify ? .justified : .natural
        style.hyphenationFactor = a.hyphenate ? 1 : 0
        // TextKit 1 resolves `.natural` to left-to-right whatever the text: an Arabic or Hebrew
        // paragraph would be left-aligned. The paragraph's first strong letter decides, as the
        // Unicode bidi rule P2 does.
        style.baseWritingDirection = writingDirection(of: text)

        var attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .paragraphStyle: style.copy(),
            .baselineOffset: max(0, (lineHeight - font.lineHeight) / 2),
            .foregroundColor: ink == .original ? ReaderPalette.of(input.palette).ink : ReaderPalette.of(input.palette).ink2,
        ]
        // Only a non-zero letter spacing is a kern: an explicit 0 turns the font's pair kerning
        // off (Core Text: "no kerning will be done at all"), 2–9 % wider text on the bundled faces.
        // A non-zero kern keeps pair kerning in TextKit 1 and adds to it (measured; `.tracking`
        // lays out the same), so the text does not jump when the slider leaves 0.
        if a.letterSpacing != 0 { attributes[.kern] = CGFloat(a.letterSpacing) }
        if let language = input.language { attributes[.languageIdentifier] = language }
        return NSAttributedString(string: text, attributes: attributes)
    }

    /// The direction of the paragraph's first strong (letter) character: right-to-left for the
    /// Hebrew, Arabic, Syriac, Thaana, NKo, Samaritan, Mandaic and other right-to-left blocks;
    /// left-to-right for any other letter; `.natural` when the text has no letter.
    static func writingDirection(of text: String) -> NSWritingDirection {
        for scalar in text.unicodeScalars where scalar.properties.isAlphabetic {
            return isRightToLeft(scalar.value) ? .rightToLeft : .leftToRight
        }
        return .natural
    }

    private static func isRightToLeft(_ v: UInt32) -> Bool {
        (0x0590...0x08FF).contains(v)       // Hebrew … Arabic Extended-A
            || (0xFB1D...0xFDFF).contains(v)  // Hebrew and Arabic presentation forms A
            || (0xFE70...0xFEFF).contains(v)  // Arabic presentation forms B
            || (0x10800...0x10FFF).contains(v)  // historic right-to-left scripts
            || (0x1E800...0x1EFFF).contains(v)  // Mende Kikakui, Adlam, Arabic mathematical symbols
    }

    /// The gap under every paragraph, in points (Android: `Spacer(paragraphSpacing.dp)`).
    static func bottomSpacing(_ appearance: ReadingAppearance) -> CGFloat {
        CGFloat(appearance.paragraphSpacing)
    }
}

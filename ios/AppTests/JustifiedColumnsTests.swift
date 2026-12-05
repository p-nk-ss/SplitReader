import MirrolitCore
import Testing
import UIKit
@testable import Mirrolit

/// Controller ruling R11: a text column is justified only when it is at least 18 em wide (its width
/// over the body font's size); a narrower one keeps the natural alignment, so TextKit 1 never
/// spreads a short line's letters. Line breaking, and so every measured height, is the same either
/// way. And the original's hyphenation language of a book the translators lack.
@MainActor
struct JustifiedColumnsTests {
    static let paragraph = "The old mill still stood at the bend of the river, though its wheel had not turned since the summer the millpond ran dry and the fish went with it downstream. Every morning the ferryman crossed before the mist had lifted, and every evening he crossed back again."

    static func input(justify: Bool, textSize: Float = 16, language: String = "en") -> ParagraphStyleInput {
        var a = ReadingAppearance.defaults
        a.justify = justify
        a.hyphenate = true
        a.textSize = textSize
        return ParagraphStyleInput(appearance: a, palette: .PAPER, language: language)
    }

    /// `text` as a column `width` points wide draws it under R11, built independently of
    /// `TextBlockView`: a justified paragraph narrower than 18 em is natural.
    static func asDrawn(_ text: NSAttributedString, width: CGFloat) -> NSAttributedString {
        guard text.length > 0, let style = text.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle,
              let font = text.attribute(.font, at: 0, effectiveRange: nil) as? UIFont,
              style.alignment == .justified, width < 18 * font.pointSize else { return text }
        let natural = style.mutableCopy() as! NSMutableParagraphStyle
        natural.alignment = .natural
        let drawn = NSMutableAttributedString(attributedString: text)
        drawn.addAttribute(.paragraphStyle, value: natural, range: NSRange(location: 0, length: drawn.length))
        return drawn
    }

    /// The alignment a view draws with after it was laid out at `width`, and the height it measured.
    static func laidOut(
        _ text: String = paragraph, language: String = "en", justify: Bool, textSize: Float = 16, width: CGFloat
    ) -> (NSTextAlignment, CGFloat) {
        let view = TextBlockView()
        view.set(ParagraphLayout.attributed(text, input(justify: justify, textSize: textSize, language: language)))
        let height = view.height(forWidth: width)
        let style = view.attributedText.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as! NSParagraphStyle
        return (style.alignment, height)
    }

    @Test("the threshold: 17.9 em natural, 18 em justified (at 16 and 30 pt); natural stays natural; no width, no decision",
          arguments: [Float(16), 30])
    func threshold(textSize: Float) {
        let em = CGFloat(textSize)
        #expect(Self.laidOut(justify: true, textSize: textSize, width: 17.9 * em).0 == .natural)
        #expect(Self.laidOut(justify: true, textSize: textSize, width: 18 * em).0 == .justified)
        #expect(Self.laidOut(justify: false, textSize: textSize, width: 30 * em).0 == .natural)
        #expect(TextBlockView.justifies(width: 18 * em, fontSize: em))
        #expect(!TextBlockView.justifies(width: 17.9 * em, fontSize: em))
        // A view not yet given a width keeps what the appearance asked for.
        let unplaced = TextBlockView()
        unplaced.set(ParagraphLayout.attributed(Self.paragraph, Self.input(justify: true, textSize: textSize)))
        let style = unplaced.attributedText.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as! NSParagraphStyle
        #expect(style.alignment == .justified)
    }

    @Test("a column that becomes wide enough is justified again, and narrow again natural (one view, its width changing)")
    func follows() {
        let view = TextBlockView()
        view.set(ParagraphLayout.attributed(Self.paragraph, Self.input(justify: true)))
        func alignment(at width: CGFloat) -> NSTextAlignment {
            _ = view.height(forWidth: width)
            return (view.attributedText.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as! NSParagraphStyle).alignment
        }
        #expect(alignment(at: 140) == .natural)
        #expect(alignment(at: 329) == .justified)
        #expect(alignment(at: 140) == .natural)
    }

    @Test("line breaking does not change: the height asked justified at 17 and 19 em is the natural-alignment height at the same width (English, and Russian with words that hyphenate)",
          arguments: [CGFloat(17), 19], [false, true])
    func heights(ems: CGFloat, russian: Bool) {
        let width = ems * 16
        let text = russian ? ParagraphLayoutTests.longRussian + " " + ParagraphLayoutTests.longRussian : Self.paragraph
        let language = russian ? "ru" : "en"
        let justified = Self.laidOut(text, language: language, justify: true, width: width).1
        let natural = Self.laidOut(text, language: language, justify: false, width: width).1
        #expect(justified == natural, "\(ems) em: \(justified) vs \(natural)")
    }

    /// The alignment of a cell's original and translation text.
    static func alignments(_ cell: ParagraphCell) -> (NSTextAlignment, NSTextAlignment?) {
        func of(_ view: TextBlockView) -> NSTextAlignment? {
            let text = view.attributedText
            guard text.length > 0 else { return nil }
            return (text.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as! NSParagraphStyle).alignment
        }
        return (of(cell.textBlock)!, of(cell.translationBlock))
    }

    @Test("in the list: one column on a phone is justified (329 pt, 20.6 em); two columns on a phone are not (about 140 pt each); two on the tablet are (about 550 pt each)")
    func inTheList() async {
        let book = TwoColumnRowTests.book
        let content = await TwoColumnRowTests.content(book)
        let a = TwoColumnRowTests.appearance { $0.justify = true }
        let row = content.index.itemIndexOf(chapter: 0, paragraph: 1)

        let one = ReaderListHarness(content: content, appearance: a, size: ReaderListHarness.phone)
        #expect(Self.alignments(one.cell(row) as! ParagraphCell).0 == .justified)
        one.close()

        let phone = ReaderListHarness(
            content: content, appearance: a, size: ReaderListHarness.phone, translation: TwoColumnRowTests.snapshot(book))
        let narrow = Self.alignments(phone.cell(row) as! ParagraphCell)
        #expect(narrow.0 == .natural && narrow.1 == .natural, "\(narrow)")
        phone.close()

        let tablet = ReaderListHarness(
            content: content, appearance: a, size: ReaderListHarness.tablet, translation: TwoColumnRowTests.snapshot(book))
        let wide = Self.alignments(tablet.cell(row) as! ParagraphCell)
        #expect(wide.0 == .justified && wide.1 == .justified, "\(wide)")
        tablet.close()
    }

    @Test("the original's language: the source when translatable; the detected code of a book the translators lack (fi); none when unknown")
    func originalLanguage() {
        #expect(OriginalLanguage.code(translatable: true, source: .english, detection: .supported(.english)) == "en")
        #expect(OriginalLanguage.code(translatable: true, source: .german, detection: .unsupported("fi")) == "de")
        #expect(OriginalLanguage.code(translatable: false, source: nil, detection: .unsupported("fi")) == "fi")
        #expect(OriginalLanguage.code(translatable: false, source: nil, detection: .unknown) == nil)
    }
}

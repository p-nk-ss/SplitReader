import MirrolitCore
import Testing
import UIKit
@testable import Mirrolit

/// Controller ruling R11: a column of a two-column row is justified only when it is at least 18 em
/// wide (its width over the body font's size); a narrower one keeps the natural alignment, so TextKit 1
/// never spreads a short line's letters. A one-column row is always justified (ruling R11a). Line
/// breaking, and so every measured height, is the same either way. And the original's hyphenation
/// language of a book the translators lack.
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

    /// `text` as a column of a two-column row `width` points wide draws it under R11, built
    /// independently of `TextBlockView`: a justified paragraph narrower than 18 em is natural.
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

    /// The alignment a column's view (`isColumn`) draws with after it was laid out at `width`, and the
    /// height it measured.
    static func laidOut(
        _ text: String = paragraph, language: String = "en", justify: Bool, textSize: Float = 16, width: CGFloat
    ) -> (NSTextAlignment, CGFloat) {
        let view = TextBlockView()
        view.isColumn = true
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
        view.isColumn = true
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

    /// A paragraph cell's original and a translation drawing, "Justify text" on, at 16 pt.
    static func drawing() -> (original: NSAttributedString, translation: TranslationDrawing) {
        let input = Self.input(justify: true)
        let text = ParagraphLayout.attributed(
            "Die alte Mühle stand noch an der Biegung des Flusses, obwohl ihr Rad sich seit jenem Sommer nicht mehr gedreht hatte.",
            input, ink: .translation)
        return (
            ParagraphLayout.attributed(Self.paragraph, input),
            TranslationDrawing(
                ratio: 0.5, originalOnRight: false, content: .text(text, note: nil), language: "de",
                palette: ReaderPalette.of(.PAPER), reduceMotion: false))
    }

    @Test("R11a: a one-column row is justified however narrow (10 em); a two-column row's columns at 17.9 em are natural, at 18 em justified")
    func oneColumnAlways() {
        let (original, translation) = Self.drawing()
        let margin: CGFloat = 32
        let cell = ParagraphCell(frame: .zero)
        cell.configure(text: original, margin: margin, spacing: 18, chapter: 0, paragraph: 1)
        #expect(cell.frames(width: 10 * 16 + 2 * margin).original.width == 160)
        #expect(Self.alignments(cell).0 == .justified)

        // Two columns of about 17.9 / 18 em each (ratio 0.5; margins, gaps and the 1 pt rule between;
        // the extra point keeps both 18 em columns at 18 em after the pixel rounding).
        for (ems, wanted) in [(CGFloat(17.9), NSTextAlignment.natural), (18, .justified)] {
            let row = 2 * (ems * 16 + margin + ParagraphCell.columnGap) + 2
            let two = ParagraphCell(frame: .zero)
            two.configure(text: original, margin: margin, spacing: 18, chapter: 0, paragraph: 1, translation: translation)
            let frames = two.frames(width: row)
            #expect(abs(frames.original.width - ems * 16) <= 1 && abs(frames.column.width - ems * 16) <= 1, "\(frames)")
            two.frame = CGRect(x: 0, y: 0, width: row, height: frames.height)
            two.layoutIfNeeded()
            let drawn = Self.alignments(two)
            #expect(drawn.0 == wanted && drawn.1 == wanted, "\(ems) em: \(drawn)")
        }
    }

    @Test("R11a: a cell reused from a two-column row into a one-column row, its original at an unchanged width, is justified again")
    func reusedIntoOneColumn() {
        let (original, translation) = Self.drawing()
        let margin: CGFloat = 32
        let cell = ParagraphCell(frame: .zero)
        cell.configure(text: original, margin: margin, spacing: 18, chapter: 0, paragraph: 1, translation: translation)
        let column = cell.frames(width: 393).original.width
        #expect(Self.alignments(cell).0 == .natural, "two columns on a phone: \(column) pt")
        // Re-set in a two-column row at the unchanged width (no layout in between): decided again.
        cell.prepareForReuse()
        cell.configure(text: original, margin: margin, spacing: 18, chapter: 0, paragraph: 2, translation: translation)
        #expect(Self.alignments(cell).0 == .natural, "re-set at an unchanged width")
        // Into a one-column row, read before any layout: the text view still has the column's width.
        cell.prepareForReuse()
        cell.configure(text: original, margin: margin, spacing: 18, chapter: 0, paragraph: 3)
        #expect(Self.alignments(cell).0 == .justified)
        // A one-column row of that text width (laid out): still justified.
        #expect(cell.frames(width: column + 2 * margin).original.width == column)
        #expect(Self.alignments(cell).0 == .justified)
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

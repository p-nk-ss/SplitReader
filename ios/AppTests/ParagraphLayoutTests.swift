import MirrolitCore
import Testing
import UIKit
@testable import Mirrolit

/// Appearance → attributed string: each rule read back from the attributes, then laid out with
/// TextKit 1 (the reader list's engine) at a fixed width.
@MainActor
struct ParagraphLayoutTests {
    static func input(
        _ change: (inout ReadingAppearance) -> Void = { _ in }, palette: ReaderThemeKey = .PAPER, language: String? = nil
    ) -> ParagraphStyleInput {
        var appearance = ReadingAppearance.defaults
        change(&appearance)
        return ParagraphStyleInput(appearance: appearance, palette: palette, language: language)
    }

    private func attributes(_ input: ParagraphStyleInput) -> [NSAttributedString.Key: Any] {
        ParagraphLayout.attributed("Some text.", input).attributes(at: 0, effectiveRange: nil)
    }

    private func style(_ input: ParagraphStyleInput) -> NSParagraphStyle {
        attributes(input)[.paragraphStyle] as! NSParagraphStyle
    }

    // MARK: Rules, read back

    @Test("the font is the chosen reading font at textSize points")
    func font() {
        let font = attributes(Self.input { $0.font = .LORA; $0.textSize = 21 })[.font] as! UIFont
        #expect(font.pointSize == 21)
        #expect(font.familyName == ReadingFont.LORA.uiFont(size: 21).familyName)
        #expect(font.familyName == "Lora")
    }

    @Test("the line height is fixed at textSize × lineHeight")
    func lineHeight() {
        let s = style(Self.input { $0.textSize = 20; $0.lineHeight = 1.75 })
        #expect(s.minimumLineHeight == 35)
        #expect(s.maximumLineHeight == 35)
        #expect(s.lineSpacing == 0)
        #expect(s.lineHeightMultiple == 0)
    }

    @Test("the glyphs are lifted by a baseline offset of (line height − font line height) / 2, never a negative one")
    func baselineOffset() {
        for font in ReadingFont.allCases {
            for lh: Float in [1.2, 1.5, 2.0] {
                let input = Self.input { $0.font = font; $0.textSize = 18; $0.lineHeight = lh }
                let attrs = attributes(input)
                let uiFont = attrs[.font] as! UIFont
                let offset = attrs[.baselineOffset] as! CGFloat
                #expect(abs(offset - max(0, (18 * CGFloat(lh) - uiFont.lineHeight) / 2)) < 0.0001, "\(font) ×\(lh)")
            }
        }
        // Literata's own line (×1.485 of its size) is taller than ×1.2: no offset; ×2.0 lifts by (36 − 26.7) / 2.
        #expect(attributes(Self.input { $0.font = .LITERATA; $0.textSize = 18; $0.lineHeight = 1.2 })[.baselineOffset] as? CGFloat == 0)
        #expect(attributes(Self.input { $0.font = .LITERATA; $0.textSize = 18; $0.lineHeight = 2.0 })[.baselineOffset] as! CGFloat > 3)
    }

    @Test("letter spacing is the kern in points; at 0 there is no kern attribute (an explicit 0 turns pair kerning off)")
    func kern() {
        #expect(attributes(Self.input { $0.letterSpacing = 1.25 })[.kern] as? CGFloat == 1.25)
        #expect(attributes(Self.input { $0.letterSpacing = 0 })[.kern] == nil)
    }

    static let kerningProbe = "AVATAR To Wave. Yes, Tomorrow LT. Type AWAY \u{201C}Ty\u{201D}"

    /// Laid out on one line: at letter spacing 0 the text keeps the font's pair kerning (the width
    /// of the same string with only the font), and a small letter spacing adds exactly that much
    /// per character, so the text does not jump when the slider leaves 0.
    @Test("pair kerning is kept at letter spacing 0 and when it leaves 0", arguments: [ReadingFont.LORA, .EB_GARAMOND, .LITERATA, .SERIF])
    func pairKerning(_ font: ReadingFont) {
        func width(_ text: NSAttributedString) -> CGFloat { TextKitLayout(text, width: 5000).lines[0].width }
        let plain = width(NSAttributedString(string: Self.kerningProbe, attributes: [.font: font.uiFont(size: 16)]))
        let zero = width(ParagraphLayout.attributed(Self.kerningProbe, Self.input { $0.font = font; $0.letterSpacing = 0 }))
        let small = width(ParagraphLayout.attributed(Self.kerningProbe, Self.input { $0.font = font; $0.letterSpacing = 0.01 }))
        let characters = CGFloat((Self.kerningProbe as NSString).length)
        #expect(abs(zero - plain) < 0.01, "\(font): \(zero) vs \(plain)")
        #expect(abs(small - (plain + characters * 0.01)) < 0.05, "\(font): \(small) vs \(plain)")
    }

    @Test("the first-line indent applies to every paragraph, the other lines start at the margin")
    func indent() {
        let s = style(Self.input { $0.textIndent = 24 })
        #expect(s.firstLineHeadIndent == 24)
        #expect(s.headIndent == 0)
    }

    @Test("justify → justified, otherwise natural alignment")
    func alignment() {
        #expect(style(Self.input { $0.justify = true }).alignment == .justified)
        #expect(style(Self.input { $0.justify = false }).alignment == .natural)
    }

    @Test("hyphenation on → factor 1, off → 0")
    func hyphenationFactor() {
        #expect(style(Self.input { $0.hyphenate = true }).hyphenationFactor == 1)
        #expect(style(Self.input { $0.hyphenate = false }).hyphenationFactor == 0)
    }

    @Test("the language attribute is the book's language when there is one, absent otherwise")
    func language() {
        #expect(attributes(Self.input(language: "ru"))[.languageIdentifier] as? String == "ru")
        #expect(attributes(Self.input(language: nil))[.languageIdentifier] == nil)
    }

    @Test("the text is the palette's ink", arguments: ReaderThemeKey.allCases)
    func colour(_ key: ReaderThemeKey) {
        #expect(attributes(Self.input(palette: key))[.foregroundColor] as? UIColor == ReaderPalette.of(key).ink)
    }

    @Test("the writing direction is the paragraph's own: its first letter decides")
    func direction() {
        func dir(_ text: String) -> NSWritingDirection {
            (ParagraphLayout.attributed(text, Self.input()).attribute(.paragraphStyle, at: 0, effectiveRange: nil)
                as! NSParagraphStyle).baseWritingDirection
        }
        #expect(dir("Some text.") == .leftToRight)
        #expect(dir("Текст.") == .leftToRight)
        #expect(dir("«12» كان يا ما كان") == .rightToLeft)
        #expect(dir("— שלום") == .rightToLeft)
        #expect(dir("1984 — Hello שלום") == .leftToRight)
        #expect(dir("12 — 34") == .natural)
    }

    @Test("paragraph spacing is not in the string: it is the cell's bottom gap")
    func paragraphSpacing() {
        let input = Self.input { $0.paragraphSpacing = 30 }
        #expect(style(input).paragraphSpacing == 0)
        #expect(style(input).paragraphSpacingBefore == 0)
        #expect(ParagraphLayout.bottomSpacing(input.appearance) == 30)
        #expect(ParagraphLayout.bottomSpacing(ReadingAppearance.defaults) == 18)
    }

    // MARK: Laid out

    @Test("a 20-word paragraph laid out 200 pt wide is taller with line height 2.0 than 1.2 by exactly lines × size × 0.8")
    func taller() {
        let text = Array(repeating: "word", count: 20).joined(separator: " ")
        let tight = TextKitLayout(ParagraphLayout.attributed(text, Self.input { $0.lineHeight = 1.2 }), width: 200)
        let loose = TextKitLayout(ParagraphLayout.attributed(text, Self.input { $0.lineHeight = 2.0 }), width: 200)
        #expect(tight.lines.count > 1)
        #expect(tight.lines.count == loose.lines.count)
        let expected = CGFloat(loose.lines.count) * 16 * 0.8
        #expect(abs((loose.height - tight.height) - expected) < 0.01, "\(loose.height) − \(tight.height) vs \(expected)")
    }

    static let longEnglish = "The international organization established comprehensive regulations concerning environmental protection and sustainable development throughout the participating countries, remarkably quickly."
    static let longRussian = "Правительство подготовило многочисленные предложения относительно экологической безопасности и устойчивого развития промышленности в отдалённых регионах страны."

    @Test("with hyphenation on, an English paragraph of long words at 120 pt breaks at least one word with a hyphen, with it off none")
    func hyphenatesEnglish() {
        let on = TextKitLayout(ParagraphLayout.attributed(Self.longEnglish, Self.input({ $0.hyphenate = true }, language: "en")), width: 120)
        let off = TextKitLayout(ParagraphLayout.attributed(Self.longEnglish, Self.input({ $0.hyphenate = false }, language: "en")), width: 120)
        // Every word fits a line by itself, so a word cut across lines is a hyphenation.
        expectEveryWordFits(Self.longEnglish, width: 120)
        #expect(on.wordsBroken > 0)
        #expect(off.wordsBroken == 0)
    }

    @Test("a Russian paragraph hyphenates when the language is ru")
    func hyphenatesRussian() {
        let on = TextKitLayout(ParagraphLayout.attributed(Self.longRussian, Self.input({ $0.hyphenate = true }, language: "ru")), width: 160)
        let off = TextKitLayout(ParagraphLayout.attributed(Self.longRussian, Self.input({ $0.hyphenate = false }, language: "ru")), width: 160)
        expectEveryWordFits(Self.longRussian, width: 160)
        #expect(on.wordsBroken > 0)
        #expect(off.wordsBroken == 0)
    }

    @Test("an Arabic paragraph's last line ends at the right edge (justify and hyphenation on)")
    func arabicLastLine() throws {
        let text = "كان يا ما كان في قديم الزمان وسالف العصر والأوان رجل يعيش في مدينة كبيرة على شاطئ البحر، وكان يحب القراءة كثيرا."
        let layout = TextKitLayout(
            ParagraphLayout.attributed(text, Self.input({ $0.justify = true; $0.hyphenate = true }, language: "ar")),
            width: 200)
        let last = try #require(layout.lines.last)
        #expect(layout.lines.count > 1)
        // The drawn ink of the last line (TextKit 1's used rects start at x = 0 whatever the alignment).
        let ink = layout.inkBounds(in: last)
        #expect(ink.minX > 10, "the last line must be short to tell its alignment: \(ink)")
        #expect(abs(ink.maxX - 200) < 2, "\(ink)")
    }

    @Test("Japanese and Chinese paragraphs (no spaces) lay out within the width", arguments: [
        "吾輩は猫である。名前はまだ無い。どこで生れたかとんと見当がつかぬ。何でも薄暗いじめじめした所でニャーニャー泣いていた事だけは記憶している。",
        "我们都是好朋友，每天一起去学校读书，放学以后一起回家，路上说说笑笑，非常开心，从来没有吵过架。",
    ])
    func cjk(_ text: String) {
        let layout = TextKitLayout(ParagraphLayout.attributed(text, Self.input()), width: 200)
        #expect(layout.lines.count > 2)
        #expect(layout.inkBounds().maxX <= 201)
    }

    static let inkSample = "Hdlbkfh gjpqy"

    /// The glyphs sit in the middle of the fixed line: the ink starts (line height − font line
    /// height) / 2 lower than in the font's own line box (measured on a bitmap of the same text laid
    /// out without a paragraph style), for every font at the smallest, default and largest line
    /// height. Where the font's line is taller than the fixed one, TextKit keeps the glyphs' bottom
    /// on the line's bottom (it ignores a negative baseline offset): the ink starts the whole
    /// shortfall higher.
    @Test("the glyphs are centred in the line, for every reading font", arguments: ReadingFont.allCases)
    func centred(_ font: ReadingFont) {
        let uiFont = font.uiFont(size: 30)
        let natural = TextKitLayout(NSAttributedString(string: Self.inkSample, attributes: [.font: uiFont]), width: 1000)
        let naturalTop = natural.inkBounds().minY
        for lh: Float in [1.2, 1.5, 2.0] {
            let layout = TextKitLayout(
                ParagraphLayout.attributed(Self.inkSample, Self.input { $0.font = font; $0.lineHeight = lh; $0.textSize = 30 }),
                width: 1000)
            let room = 30 * CGFloat(lh) - uiFont.lineHeight
            let expected = naturalTop + (room >= 0 ? room / 2 : room)
            let top = layout.inkBounds().minY
            #expect(layout.lines.count == 1)
            #expect(abs(top - expected) <= 0.75, "\(font) ×\(lh): ink top \(top), expected \(expected)")
        }
    }

    /// Ascenders and descenders stay inside the laid-out paragraph at the smallest and the largest
    /// line height (rendered to a bitmap). At ×1.2 the descenders of some faces reach up to 1 pt
    /// (at 30 pt) past the last line: the font's own descent is shorter than its "gjpqy", and there
    /// is no room left in the line. That pixel lies in the paragraph gap (at least 4 pt), so the
    /// cell must not clip to its text bounds.
    @Test("no reading font's ink leaves the paragraph at line height 1.2 or 2.0 by more than 1 pt", arguments: ReadingFont.allCases)
    func inkInside(_ font: ReadingFont) {
        for lh: Float in [1.2, 2.0] {
            let text = "Hdlbkfh gjpqy Hdlbk gjpqy Hdlbkfh gjpqy"
            let layout = TextKitLayout(
                ParagraphLayout.attributed(text, Self.input { $0.font = font; $0.lineHeight = lh; $0.textSize = 30 }),
                width: 260)
            let ink = layout.inkBounds()
            #expect(layout.lines.count > 1)
            #expect(ink.minY >= 0 && ink.maxY <= layout.height + 1, "\(font) ×\(lh): ink \(ink) in height \(layout.height)")
        }
    }

    private func expectEveryWordFits(_ text: String, width: CGFloat, sourceLocation: SourceLocation = #_sourceLocation) {
        let attrs = ParagraphLayout.attributed("x", Self.input()).attributes(at: 0, effectiveRange: nil)
        for word in text.split(separator: " ") {
            let w = NSAttributedString(string: String(word), attributes: attrs).size().width
            #expect(w < width, "\(word) is \(w) pt: it would break without hyphenation", sourceLocation: sourceLocation)
        }
    }
}

/// One paragraph laid out by TextKit 1 at a width, no line-fragment padding.
@MainActor
struct TextKitLayout {
    let storage: NSTextStorage
    let manager = NSLayoutManager()
    let container: NSTextContainer
    /// Each line's used rect.
    private(set) var lines: [CGRect] = []
    /// Each line's character range.
    private(set) var ranges: [NSRange] = []

    init(_ text: NSAttributedString, width: CGFloat) {
        storage = NSTextStorage(attributedString: text)
        container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        manager.ensureLayout(for: container)
        var lines: [CGRect] = []
        var ranges: [NSRange] = []
        let manager = manager
        manager.enumerateLineFragments(forGlyphRange: manager.glyphRange(for: container)) { _, used, _, glyphs, _ in
            lines.append(used)
            ranges.append(manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil))
        }
        self.lines = lines
        self.ranges = ranges
    }

    var height: CGFloat { manager.usedRect(for: container).height }

    /// Line breaks that fall between two letters (a word cut across lines).
    var wordsBroken: Int {
        let text = storage.string as NSString
        return ranges.dropLast().filter { range in
            let end = range.location + range.length
            guard end > 0, end < text.length else { return false }
            let before = text.character(at: end - 1), after = text.character(at: end)
            return Self.isLetter(before) && Self.isLetter(after)
        }.count
    }

    private static func isLetter(_ unit: unichar) -> Bool {
        guard let scalar = Unicode.Scalar(unit) else { return false }
        return CharacterSet.letters.contains(scalar)
    }

    /// The bounding box of the drawn ink, in layout coordinates, within the rows of `band` (nil:
    /// everywhere). Drawn at 2× into an 8-bit RGBA bitmap with an 80 pt margin all round, so ink
    /// outside the used rect is seen.
    func inkBounds(in band: CGRect? = nil) -> CGRect {
        let margin = CGFloat(80), scale = CGFloat(2)
        let w = Int(((container.size.width + 2 * margin) * scale).rounded(.up))
        let h = Int(((height + 2 * margin) * scale).rounded(.up))
        guard let context = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return .null }
        // UIKit coordinates: origin top left, y down, 1 unit = 1 pt.
        context.translateBy(x: 0, y: CGFloat(h))
        context.scaleBy(x: scale, y: -scale)
        context.setFillColor(UIColor.white.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: CGFloat(w), height: CGFloat(h)))
        UIGraphicsPushContext(context)
        manager.drawGlyphs(forGlyphRange: manager.glyphRange(for: container), at: CGPoint(x: margin, y: margin))
        UIGraphicsPopContext()
        guard let data = context.data else { return .null }
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        let rows = band.map { (Int(($0.minY + margin) * scale), Int(($0.maxY + margin) * scale)) } ?? (0, h)
        var minX = Int.max, maxX = Int.min, minY = Int.max, maxY = Int.min
        for y in max(rows.0, 0)..<min(rows.1, h) {
            for x in 0..<w {
                let p = y * w * 4 + x * 4
                if bytes[p] < 200 || bytes[p + 1] < 200 || bytes[p + 2] < 200 {
                    minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                }
            }
        }
        guard minY <= maxY else { return .null }
        return CGRect(x: CGFloat(minX) / scale - margin, y: CGFloat(minY) / scale - margin,
                      width: CGFloat(maxX - minX + 1) / scale, height: CGFloat(maxY - minY + 1) / scale)
    }
}

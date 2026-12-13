import MirrolitCore
import Testing
import UIKit
@testable import Mirrolit

/// Plan 2D Task 3: the original's geometry (point → character, the selection's two ends) and the
/// highlight with its handles, in hosted paragraph cells. Expected places come from a TextKit 1 stack of
/// our own laid out like the view's (`Oracle`), never from the code under test.
@MainActor
struct TextSelectionGeometryTests {
    /// The three ways a line is set.
    enum Setting: String, CaseIterable, CustomTestStringConvertible {
        case natural, justified, hyphenated
        var testDescription: String { rawValue }

        var appearance: ReadingAppearance {
            var a = ReadingAppearance.defaults
            a.justify = self == .justified
            a.hyphenate = self == .hyphenated
            if self == .hyphenated { a.textSize = 24 }
            return a
        }

        /// Long words in the hyphenated setting, so lines end in a split word.
        var text: String {
            switch self {
            case .natural, .justified:
                "The river ran slowly past the mill, and the miller's daughter watched the water carry leaves "
                    + "toward the sea while the evening light turned the stones to gold. Nobody came down the "
                    + "lane that night; the dogs slept and the wheel turned on in the dark."
            case .hyphenated:
                "Notwithstanding extraordinarily incomprehensible circumstances, the internationalization "
                    + "committee's representatives characteristically misunderstood straightforward "
                    + "recommendations, counterproductively overcomplicating responsibilities."
            }
        }
    }

    /// The view's text laid out again by a stack of our own, as `TextBlockView` sets it up.
    @MainActor
    struct Oracle {
        let storage: NSTextStorage
        let layout = NSLayoutManager()
        let container: NSTextContainer

        init(_ view: TextBlockView) {
            storage = NSTextStorage(attributedString: view.attributedText)
            container = NSTextContainer(size: CGSize(width: view.textFrame.width, height: .greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            layout.addTextContainer(container)
            layout.usesFontLeading = true
            storage.addLayoutManager(layout)
            layout.ensureLayout(for: container)
        }

        /// The glyphs' box of the character at `index`, in text coordinates.
        func box(_ index: Int) -> CGRect {
            rect(layout.glyphRange(forCharacterRange: NSRange(location: index, length: 1), actualCharacterRange: nil))
        }

        /// The box of one line's `glyphs` as a selection draws it (`boundingRect(forGlyphRange:)` is
        /// wrong for a single glyph in a right-to-left run: measured 41 pt wide).
        func rect(_ glyphs: NSRange) -> CGRect {
            var union = CGRect.null
            layout.enumerateEnclosingRects(
                forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: container
            ) { r, _ in union = union.union(r) }
            return union
        }

        func lineBottom(_ index: Int) -> CGFloat {
            let glyph = layout.glyphIndexForCharacter(at: index)
            return layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).maxY
        }

        var lines: [(rect: CGRect, glyphs: NSRange)] {
            var lines: [(CGRect, NSRange)] = []
            layout.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: layout.numberOfGlyphs)) {
                rect, _, _, glyphs, _ in lines.append((rect, glyphs))
            }
            return lines
        }

        /// The characters of a line's glyphs.
        func characters(_ glyphs: NSRange) -> NSRange {
            layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        }

        /// The hyphen hyphenation added at the end of a line: a glyph more than the line has
        /// characters (TextKit maps it to the letter before it), nil when the line has none.
        func hyphenGlyph(_ glyphs: NSRange) -> Int? {
            glyphs.length > characters(glyphs).length ? NSMaxRange(glyphs) - 1 : nil
        }
    }

    static func content(_ book: Book) async -> ReaderContent {
        await ReaderContent.make(book: book, showIllustrations: true, sizes: PictureSizes())
    }

    /// A harness on a book in `language` whose chapter 0 has `paragraphs`, and the cell of paragraph
    /// `paragraph`. (TextKit hyphenates only text with a language.)
    static func open(
        _ paragraphs: [String], paragraph: Int = 0, appearance: ReadingAppearance = .defaults,
        translation: Bool = false, size: CGSize = ReaderListHarness.phone, language: String? = "en"
    ) async -> (ReaderListHarness, ParagraphCell, ReaderContent) {
        let book = makeBook([("One", paragraphs, [])])
        let content = await content(book)
        let snapshot = translation ? TwoColumnRowTests.snapshot(book) : .off
        let h = ReaderListHarness(
            content: content, appearance: appearance, size: size, translation: snapshot, sourceLanguage: language)
        let cell = h.cell(content.index.itemIndexOf(chapter: 0, paragraph: paragraph)) as! ParagraphCell
        return (h, cell, content)
    }

    /// A point of the text (text coordinates) in the cell's coordinates.
    static func inCell(_ cell: ParagraphCell, _ p: CGPoint) -> CGPoint {
        cell.textBlock.convert(
            CGPoint(x: p.x + TextBlockView.inkOutset, y: p.y + TextBlockView.inkOutset), to: cell)
    }

    static func centre(_ r: CGRect) -> CGPoint { CGPoint(x: r.midX, y: r.midY) }

    /// The words of `text` (runs between spaces) as UTF-16 ranges.
    static func words(_ text: String) -> [Range<Int>] {
        var words: [Range<Int>] = []
        var start: Int?
        let units = Array(text.utf16)
        for (i, u) in units.enumerated() {
            if u == 0x20 {
                if let s = start { words.append(s..<i) }
                start = nil
            } else if start == nil {
                start = i
            }
        }
        if let s = start { words.append(s..<units.count) }
        return words
    }

    // MARK: Point → character

    @Test("the centre of every word's first and last glyph gives that character's index (natural, justified, hyphenated)",
          arguments: Setting.allCases)
    func indexAtWordEdges(setting: Setting) async {
        let (h, cell, _) = await Self.open([setting.text], appearance: setting.appearance)
        defer { h.close() }
        let oracle = Oracle(cell.textBlock)
        var misses: [String] = []
        for word in Self.words(setting.text) {
            for index in [word.lowerBound, word.upperBound - 1] {
                let got = cell.originalIndex(at: Self.inCell(cell, Self.centre(oracle.box(index))))
                if got != index { misses.append("\(index) → \(got.map(String.init) ?? "nil")") }
            }
        }
        #expect(misses.isEmpty, "\(setting): \(misses)")
    }

    @Test("a word split by a hyphen: its two halves and the inserted hyphen all give indices in that word")
    func hyphenatedWord() async throws {
        let setting = Setting.hyphenated
        let (h, cell, _) = await Self.open([setting.text], appearance: setting.appearance)
        defer { h.close() }
        let oracle = Oracle(cell.textBlock)
        let text = setting.text as NSString
        let letters = CharacterSet.letters
        func isLetter(_ i: Int) -> Bool {
            i >= 0 && i < text.length && letters.contains(UnicodeScalar(text.character(at: i))!)
        }
        // A line that ends inside a word, with the hyphen glyph TextKit added.
        let split = try #require(oracle.lines.first { line in
            let chars = oracle.characters(line.glyphs)
            return isLetter(NSMaxRange(chars) - 1) && isLetter(NSMaxRange(chars))
                && oracle.hyphenGlyph(line.glyphs) != nil
        }, "no line ends in a hyphenated word")
        let end = NSMaxRange(oracle.characters(split.glyphs))
        let word = try #require(Self.words(setting.text).first { $0.contains(end) })
        let hyphen = oracle.hyphenGlyph(split.glyphs)!
        func glyph(_ g: Int) -> CGPoint { Self.centre(oracle.rect(NSRange(location: g, length: 1))) }
        // Each probe's own glyph; the hyphen reads as the letter before it, the end of the first half.
        let probes: [(String, CGPoint, Int)] = [
            ("last letter before the break", glyph(oracle.layout.glyphIndexForCharacter(at: end - 1)), end - 1),
            ("first letter after the break", glyph(oracle.layout.glyphIndexForCharacter(at: end)), end),
            ("the hyphen", glyph(hyphen), end - 1),
        ]
        for (name, point, expected) in probes {
            let got = cell.originalIndex(at: Self.inCell(cell, point))
            #expect(got == expected && got.map(word.contains) == true, "\(name): \(got.map(String.init) ?? "nil"), word \(word)")
        }
    }

    @Test("off the text gives nil: the first-line indent, the gap after a short last line, above the first line, below the last, the margin, the translation column")
    func offTheText() async throws {
        var a = ReadingAppearance.defaults
        a.textIndent = 40
        a.justify = true
        let (h, cell, _) = await Self.open(
            [Setting.natural.text + " End.", "Another paragraph to sit beside."], appearance: a, translation: true)
        defer { h.close() }
        let oracle = Oracle(cell.textBlock)
        let lines = oracle.lines
        let first = lines.first!.rect, last = lines.last!.rect
        let lastInk = oracle.rect(lines.last!.glyphs)
        try #require(lastInk.maxX < last.maxX - 30, "the last line is not short: \(lastInk) in \(last)")
        // Sanity: the first glyph right after the indent is text.
        #expect(cell.originalIndex(at: Self.inCell(cell, Self.centre(oracle.box(0)))) == 0)
        let places: [(String, CGPoint)] = [
            ("indent", Self.inCell(cell, CGPoint(x: 20, y: first.midY))),
            ("after the short last line", Self.inCell(cell, CGPoint(x: lastInk.maxX + 10, y: last.midY))),
            ("above the first line", Self.inCell(cell, CGPoint(x: first.midX, y: -2))),
            ("below the last line", Self.inCell(cell, CGPoint(x: 10, y: last.maxY + 2))),
            ("the margin", CGPoint(x: 10, y: Self.inCell(cell, CGPoint(x: 0, y: first.midY)).y)),
            ("the translation column", cell.translationColumn.convert(
                CGPoint(x: cell.translationColumn.bounds.midX, y: 10), to: cell)),
        ]
        for (name, point) in places {
            #expect(cell.originalIndex(at: point) == nil, "\(name): \(point)")
        }
    }

    @Test("a right-to-left paragraph: indices at its letters; the selection starts at the right edge of its first letter and ends at the left edge of its last")
    func rightToLeft() async throws {
        let text = String(repeating: "שלום עולם ומלואו כאן ", count: 12).trimmingCharacters(in: .whitespaces)
        let (h, cell, _) = await Self.open([text], language: "he")
        defer { h.close() }
        let oracle = Oracle(cell.textBlock)
        // The first letter is on the right of the line.
        try #require(oracle.box(0).minX > oracle.box(3).maxX)
        for word in Self.words(text) {
            for index in [word.lowerBound, word.upperBound - 1] {
                #expect(cell.originalIndex(at: Self.inCell(cell, Self.centre(oracle.box(index)))) == index, "\(index)")
            }
        }
        let anchors = cell.textBlock.edgeAnchors(for: 0..<4)!
        let o = TextBlockView.inkOutset
        #expect(anchors.start == CGPoint(x: oracle.box(0).maxX + o, y: oracle.lineBottom(0) + o))
        #expect(anchors.end == CGPoint(x: oracle.box(3).minX + o, y: oracle.lineBottom(3) + o))
    }

    @Test("a paragraph taller than bandedAbove: a character far down gives its index; its anchors are where it is")
    func bandedParagraph() async throws {
        let text = String(repeating: "The river ran slowly past the mill while the daughter watched. ", count: 120) + "Last."
        let (h, cell, _) = await Self.open([text])
        defer { h.close() }
        #expect(cell.textBlock.isBanded)
        let oracle = Oracle(cell.textBlock)
        let last = Self.words(text).last!
        try #require(oracle.box(last.lowerBound).minY > TextBlockView.bandedAbove)
        #expect(cell.originalIndex(at: Self.inCell(cell, Self.centre(oracle.box(last.lowerBound)))) == last.lowerBound)
        let anchors = cell.textBlock.edgeAnchors(for: last)!
        let o = TextBlockView.inkOutset
        #expect(anchors.start == CGPoint(x: oracle.box(last.lowerBound).minX + o, y: oracle.lineBottom(last.lowerBound) + o))
    }

    // MARK: The two ends

    @Test("a range over two lines: the start at the bottom-left of its first letter on line 1, the end at the bottom-right of its last on line 2; the handles' centres 12 pt below them")
    func anchorsOverTwoLines() async throws {
        let text = Setting.natural.text
        let (h, cell, _) = await Self.open([text], appearance: Setting.natural.appearance)
        defer { h.close() }
        let oracle = Oracle(cell.textBlock)
        let lines = oracle.lines
        try #require(lines.count >= 2)
        let words = Self.words(text)
        let line1 = oracle.characters(lines[0].glyphs), line2 = oracle.characters(lines[1].glyphs)
        let from = try #require(words.last { $0.lowerBound < NSMaxRange(line1) })
        let to = try #require(words.first { $0.lowerBound >= line2.location })
        let range = from.lowerBound..<to.upperBound
        let o = TextBlockView.inkOutset
        let start = CGPoint(x: oracle.box(range.lowerBound).minX + o, y: lines[0].rect.maxY + o)
        let end = CGPoint(x: oracle.box(range.upperBound - 1).maxX + o, y: lines[1].rect.maxY + o)
        let anchors = try #require(cell.textBlock.edgeAnchors(for: range))
        #expect(anchors.start == start)
        #expect(anchors.end == end)
        try #require(start.y < end.y)

        cell.setSelection(range, palette: .PAPER)
        let centres = try #require(cell.handleCentres())
        let block = cell.textBlock
        #expect(centres.start == block.convert(CGPoint(x: start.x, y: start.y + 12), to: cell))
        #expect(centres.end == block.convert(CGPoint(x: end.x, y: end.y + 12), to: cell))
        // The drawn handles: a 12 pt line down from each anchor to a dot of radius 6.
        let handles = cell.handles
        #expect(handles.isShowing)
        let startFrame = handles.start.convert(handles.start.bounds, to: cell)
        #expect(startFrame.minX == centres.start.x - 6 && startFrame.width == 12)
        #expect(startFrame.minY == centres.start.y - 12 && startFrame.maxY == centres.start.y + 6)
        let endFrame = handles.end.convert(handles.end.bounds, to: cell)
        #expect(endFrame.midX == centres.end.x && endFrame.maxY == centres.end.y + 6)
        #expect(handles.start.accessibilityIdentifier == "selection_handle_start" && handles.start.accessibilityLabel == "Selection start")
        #expect(handles.end.accessibilityIdentifier == "selection_handle_end" && handles.end.accessibilityLabel == "Selection end")
        #expect(handles.start.isAccessibilityElement && handles.end.isAccessibilityElement)
        #expect(!handles.isUserInteractionEnabled)
    }

    // MARK: The highlight

    @Test("a highlight changes no line and no height (natural, justified, hyphenated); it colours the range accentSoft / accent and underlines its first and last letters only",
          arguments: Setting.allCases)
    func highlightKeepsLayout(setting: Setting) async {
        let (h, cell, _) = await Self.open([setting.text, "Next."], appearance: setting.appearance)
        defer { h.close() }
        let block = cell.textBlock
        let width = block.textFrame.width
        let lines = block.lineFragments
        let height = block.height(forWidth: width)
        let measured = cell.measure(width: cell.bounds.width)
        // The whole text but a few letters at each end: most lines change colour.
        let units = (setting.text as NSString).length
        let range = 4..<(units - 3)
        cell.setSelection(range, palette: .PAPER)
        h.layout()
        #expect(block.highlight == range)
        let after = block.lineFragments
        #expect(after.count == lines.count)
        #expect(zip(after, lines).allSatisfy { $0.rect == $1.rect && $0.glyphs == $1.glyphs }, "\(setting)")
        #expect(block.height(forWidth: width) == height)
        #expect(cell.measure(width: cell.bounds.width) == measured)

        let paper = ReaderPalette.of(.PAPER)
        let text = block.attributedText
        func colour(_ key: NSAttributedString.Key, _ i: Int) -> UIColor? { text.attribute(key, at: i, effectiveRange: nil) as? UIColor }
        func underlined(_ i: Int) -> Bool { (text.attribute(.underlineStyle, at: i, effectiveRange: nil) as? Int ?? 0) != 0 }
        #expect(colour(.backgroundColor, 4) == paper.accentSoft && colour(.backgroundColor, units - 4) == paper.accentSoft)
        #expect(colour(.foregroundColor, 4) == paper.accent && colour(.foregroundColor, 20) == paper.accent)
        #expect(colour(.backgroundColor, 3) == nil && colour(.backgroundColor, units - 3) == nil)
        #expect(colour(.foregroundColor, 3) == paper.ink && colour(.foregroundColor, units - 1) == paper.ink)
        #expect(underlined(4) && underlined(units - 4))
        #expect(!underlined(3) && !underlined(5) && !underlined(units - 5) && !underlined(units - 3))
    }

    @Test("the underline takes whole characters: an emoji at an end is underlined whole")
    func underlineWholeCharacters() async {
        let text = "Look 👍🏽 here"
        let (h, cell, _) = await Self.open([text])
        defer { h.close() }
        let ns = text as NSString
        let emoji = ns.range(of: "👍🏽")
        cell.setSelection(emoji.location..<NSMaxRange(emoji), palette: .PAPER)
        let attributed = cell.textBlock.attributedText
        var range = NSRange()
        let style = attributed.attribute(.underlineStyle, at: emoji.location, longestEffectiveRange: &range, in: NSRange(location: 0, length: ns.length))
        #expect(style != nil)
        #expect(range == emoji)
    }

    @Test("the highlight survives a re-configure of its cell (a theme change re-configures the rows on screen) and is gone after setSelection(nil)")
    func survivesReconfigure() async throws {
        let (h, cell, content) = await Self.open([Setting.natural.text, "Next."])
        defer { h.close() }
        let row = content.index.itemIndexOf(chapter: 0, paragraph: 0)
        // Through the list since Task 4: the list owns the selection and draws it on every configure.
        h.controller.setSelection(ListSelection(chapter: 0, paragraph: 0, range: 4..<9))
        #expect(cell.textBlock.highlight == 4..<9)
        var a = ReadingAppearance.defaults
        a.theme = .SEPIA
        let configuredBefore = cell.textBlock.attributedText.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor
        h.update(appearance: a)
        let now = h.list.cellForItem(at: IndexPath(item: row, section: 0)) as! ParagraphCell
        // UIKit keeps the cell for a re-configure (and, measured, even for `reloadItems`): a precondition.
        try #require(now === cell)
        // The text was set again (the theme's ink), and the highlight applied again.
        let ink = now.textBlock.attributedText.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor
        #expect(ink == ReaderPalette.of(.SEPIA).ink && ink != configuredBefore)
        #expect(now.textBlock.highlight == 4..<9)
        #expect(now.textBlock.attributedText.attribute(.backgroundColor, at: 5, effectiveRange: nil) as? UIColor == ReaderPalette.of(.SEPIA).accentSoft)
        #expect(now.handles.isShowing && now.handleCentres() != nil)

        now.setSelection(nil, palette: .PAPER)
        let text = now.textBlock.attributedText
        var anyBackground = false, anyUnderline = false
        text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attributes, _, _ in
            if attributes[.backgroundColor] != nil { anyBackground = true }
            if attributes[.underlineStyle] != nil { anyUnderline = true }
        }
        #expect(!anyBackground && !anyUnderline)
        #expect(text.attribute(.foregroundColor, at: 5, effectiveRange: nil) as? UIColor == ReaderPalette.of(.SEPIA).ink)
        #expect(now.textBlock.highlight == nil && !now.handles.isShowing && now.handleCentres() == nil)
    }

    @Test("a cell bound to another paragraph shows no highlight: configured again for another paragraph, and reused by the list after a scroll")
    func otherParagraphShowsNone() async throws {
        let paragraphs = prose(200)
        let (h, cell, _) = await Self.open(paragraphs, paragraph: 1)
        defer { h.close() }
        cell.setSelection(10..<15, palette: .PAPER)
        #expect(cell.textBlock.highlight == 10..<15)
        // The list takes the cell for another row as it moves down the book.
        let selectedRow = cell.row
        var reused: ParagraphCell?
        for p in stride(from: 4, to: 190, by: 3) where reused == nil {
            h.jump(ReadingPosition(chapter: 0, paragraph: p))
            reused = h.list.visibleCells.compactMap { $0 as? ParagraphCell }.first { $0 === cell && $0.row != selectedRow }
        }
        let shown = try #require(reused, "the cell was not reused on screen")
        #expect(shown.textBlock.highlight == nil && !shown.handles.isShowing && shown.handleCentres() == nil)
        for case let other as ParagraphCell in h.list.visibleCells {
            #expect(other.textBlock.highlight == nil && !other.handles.isShowing)
        }
        // Configured directly for another paragraph, without going back to the pool.
        let visible = h.list.visibleCells.compactMap { $0 as? ParagraphCell }.first!
        visible.setSelection(2..<6, palette: .PAPER)
        #expect(visible.textBlock.highlight == 2..<6)
        visible.configure(
            text: ParagraphLayout.attributed(paragraphs[3], ParagraphStyleInput(appearance: .defaults, palette: .PAPER, language: nil)),
            margin: 32, spacing: 18, chapter: 0, paragraph: 3)
        #expect(visible.textBlock.highlight == nil && !visible.handles.isShowing)
    }

    @Test("the translation column's alpha is set as asked and back to 1 for a cell from the pool; the handles are listed for VoiceOver in a two-column row while shown")
    func translationAlphaAndAccessibility() async {
        let (h, cell, _) = await Self.open(prose(3), paragraph: 1, translation: true)
        defer { h.close() }
        cell.setTranslationAlpha(0.25)
        #expect(cell.translationColumn.alpha == 0.25)
        cell.setSelection(0..<9, palette: .NIGHT)
        let elements = cell.accessibilityElements as? [NSObject] ?? []
        #expect(elements.contains(cell.handles.start) && elements.contains(cell.handles.end))
        #expect(elements.first === cell.textBlock)
        cell.setSelection(nil, palette: .NIGHT)
        let without = cell.accessibilityElements as? [NSObject] ?? []
        #expect(!without.contains(cell.handles.start) && without.contains(cell.textBlock))
        cell.prepareForReuse()
        #expect(cell.translationColumn.alpha == 1)
    }

    // MARK: Z-order

    @Test("the handles may reach below their cell: the next row's cell is not drawn over them")
    func handlesAboveNextRow() async throws {
        var a = ReadingAppearance.defaults
        a.paragraphSpacing = 4
        let paragraphs = prose(6)
        let book = makeBook([("One", paragraphs, [])])
        let content = await Self.content(book)
        let h = ReaderListHarness(content: content, appearance: a)
        defer { h.close() }
        for p in 0..<5 {
            let row = content.index.itemIndexOf(chapter: 0, paragraph: p)
            let cell = try #require(h.cell(row) as? ParagraphCell)
            let next = try #require(h.cell(row + 1) as? ParagraphCell)
            let last = Self.words(paragraphs[p]).last!
            cell.setSelection(last, palette: .PAPER)
            h.layout()
            let end = cell.handles.end.convert(cell.handles.end.bounds, to: h.list)
            #expect(end.maxY > cell.frame.maxY, "row \(row): the handle does not overhang")
            #expect(end.intersects(next.frame))
            #expect(Self.drawnAbove(cell, next, in: h.list), "row \(row) under row \(row + 1)")
            cell.setSelection(nil, palette: .PAPER)
            h.layout()
            #expect(cell.layer.zPosition == next.layer.zPosition, "row \(row) stays lifted")
        }
    }

    /// Whether `a` is composited above its sibling `b`.
    static func drawnAbove(_ a: UIView, _ b: UIView, in parent: UIView) -> Bool {
        if a.layer.zPosition != b.layer.zPosition { return a.layer.zPosition > b.layer.zPosition }
        let views = parent.subviews
        return views.firstIndex(of: a)! > views.firstIndex(of: b)!
    }

    // MARK: Fix round 1: off-centre points, whole characters, lines, mixed direction

    @Test("the character under the point, not the nearest caret: near both edges of a glyph, on the edge two glyphs share (the right-hand one), near the inserted hyphen's right edge")
    func offCentrePoints() async throws {
        let (h, cell, _) = await Self.open([Setting.natural.text], appearance: Setting.natural.appearance)
        defer { h.close() }
        let oracle = Oracle(cell.textBlock)
        var misses: [String] = []
        for word in Self.words(Setting.natural.text).prefix(8) {
            for i in word {
                let box = oracle.box(i)
                for (name, x) in [("left edge", box.minX + 0.5), ("right edge", box.maxX - 0.5)] {
                    let got = cell.originalIndex(at: Self.inCell(cell, CGPoint(x: x, y: box.midY)))
                    if got != i { misses.append("\(i) \(name) → \(got.map(String.init) ?? "nil")") }
                }
                // The edge shared with the next letter of the word belongs to the next letter.
                if i + 1 < word.upperBound {
                    let next = oracle.box(i + 1)
                    try #require(abs(next.minX - box.maxX) < 0.001, "letters \(i) and \(i + 1) do not touch")
                    let got = cell.originalIndex(at: Self.inCell(cell, CGPoint(x: next.minX, y: box.midY)))
                    if got != i + 1 { misses.append("\(i)|\(i + 1) shared edge → \(got.map(String.init) ?? "nil")") }
                }
            }
        }
        #expect(misses.isEmpty, "\(misses)")

        let hyphenated = Setting.hyphenated
        let (h2, cell2, _) = await Self.open([hyphenated.text], appearance: hyphenated.appearance)
        defer { h2.close() }
        let oracle2 = Oracle(cell2.textBlock)
        let split = try #require(oracle2.lines.first { oracle2.hyphenGlyph($0.glyphs) != nil })
        let end = NSMaxRange(oracle2.characters(split.glyphs))
        let hyphen = oracle2.rect(NSRange(location: oracle2.hyphenGlyph(split.glyphs)!, length: 1))
        #expect(cell2.originalIndex(at: Self.inCell(cell2, CGPoint(x: hyphen.maxX - 0.5, y: hyphen.midY))) == end - 1)
        #expect(cell2.originalIndex(at: Self.inCell(cell2, CGPoint(x: hyphen.minX + 0.5, y: hyphen.midY))) == end - 1)
    }

    @Test("an emoji and a letter with a combining mark give their whole character's start, from anywhere on them; their anchors are their outer edges")
    func wholeCharacters() async throws {
        let text = "Look 👍🏽 at the cafe\u{301} now"
        let (h, cell, _) = await Self.open([text])
        defer { h.close() }
        let oracle = Oracle(cell.textBlock)
        let ns = text as NSString
        let emoji = ns.rangeOfComposedCharacterSequence(at: ns.range(of: "👍🏽").location)
        let accented = ns.rangeOfComposedCharacterSequence(at: ns.range(of: "e\u{301}").location)
        try #require(emoji.length == 4 && accented.length == 2)
        let o = TextBlockView.inkOutset
        for (name, r) in [("emoji", emoji), ("é", accented)] {
            let box = oracle.rect(oracle.layout.glyphRange(forCharacterRange: r, actualCharacterRange: nil))
            for x in [box.minX + 0.5, box.midX, box.maxX - 0.5] {
                let got = cell.originalIndex(at: Self.inCell(cell, CGPoint(x: x, y: box.midY)))
                #expect(got == r.location, "\(name) at \(x - box.minX) of \(box.width): \(got.map(String.init) ?? "nil")")
            }
            let anchors = try #require(cell.textBlock.edgeAnchors(for: r.location..<NSMaxRange(r)))
            #expect(anchors.start.x == box.minX + o && anchors.end.x == box.maxX + o, "\(name): \(anchors) vs \(box)")
        }
    }

    @Test("Devanagari: a consonant with its vowel sign drawn before it (कि) is one character — its start from anywhere on it, its anchors at its outer edges")
    func devanagariCluster() async throws {
        let text = "किताब और कविता पढ़ना अच्छा है"
        let (h, cell, _) = await Self.open([text], language: "hi")
        defer { h.close() }
        let oracle = Oracle(cell.textBlock)
        let ns = text as NSString
        let o = TextBlockView.inkOutset
        for start in [0, ns.range(of: "कवि").location + 1] {
            let r = ns.rangeOfComposedCharacterSequence(at: start)
            try #require(r.length == 2, "\(r)")
            let box = oracle.rect(oracle.layout.glyphRange(forCharacterRange: r, actualCharacterRange: nil))
            for x in stride(from: box.minX + 0.5, to: box.maxX, by: 1) {
                let got = cell.originalIndex(at: Self.inCell(cell, CGPoint(x: x, y: box.midY)))
                #expect(got == r.location, "\(r) at \(x - box.minX) of \(box.width): \(got.map(String.init) ?? "nil")")
            }
            let anchors = try #require(cell.textBlock.edgeAnchors(for: r.location..<NSMaxRange(r)))
            #expect(anchors.start.x == box.minX + o && anchors.end.x == box.maxX + o, "\(r): \(anchors) vs \(box)")
        }
    }

    @Test("the edge between two lines belongs to the lower line; a point just above it to the upper one")
    func betweenTwoLines() async throws {
        let (h, cell, _) = await Self.open([Setting.natural.text], appearance: Setting.natural.appearance)
        defer { h.close() }
        let oracle = Oracle(cell.textBlock)
        let lines = oracle.lines
        try #require(lines.count >= 3)
        for k in 0..<2 {
            let upper = oracle.characters(lines[k].glyphs), lower = oracle.characters(lines[k + 1].glyphs)
            let x = oracle.box(lower.location).midX
            let below = cell.originalIndex(at: Self.inCell(cell, CGPoint(x: x, y: lines[k].rect.maxY)))
            let above = cell.originalIndex(at: Self.inCell(cell, CGPoint(x: x, y: lines[k].rect.maxY - 0.5)))
            #expect(below == lower.location, "line \(k + 1): \(below.map(String.init) ?? "nil")")
            #expect(above.map { NSLocationInRange($0, upper) } == true, "line \(k): \(above.map(String.init) ?? "nil") not in \(upper)")
        }
    }

    @Test("a paragraph with no spaces (Chinese): every character's centre gives its index")
    func noSpaces() async throws {
        let text = String(repeating: "我们都是好朋友，每天一起去学校读书，放学以后一起回家，路上说说笑笑，非常开心。", count: 3)
        let (h, cell, _) = await Self.open([text], language: "zh")
        defer { h.close() }
        let oracle = Oracle(cell.textBlock)
        try #require(oracle.lines.count > 2)
        var misses: [String] = []
        for i in 0..<(text as NSString).length {
            let got = cell.originalIndex(at: Self.inCell(cell, Self.centre(oracle.box(i))))
            if got != i { misses.append("\(i) → \(got.map(String.init) ?? "nil")") }
        }
        #expect(misses.isEmpty, "\(misses)")
    }

    @Test("mixed direction: a Latin word and a number inside a Hebrew paragraph run left to right, a Hebrew word inside an English one right to left — the handles sit at the run's own outer edges",
          arguments: ["he-latin", "he-number", "en-hebrew"])
    func mixedDirection(_ fixture: String) async throws {
        let (text, word, language) = switch fixture {
        case "he-latin": ("שלום Paris עולם ומלואו כאן והנה עוד מילים", "Paris", "he")
        case "he-number": ("שלום 2024 עולם ומלואו כאן והנה עוד מילים", "2024", "he")
        default: ("Hello שלום world, and some more words follow here.", "שלום", "en")
        }
        let (h, cell, _) = await Self.open([text], language: language)
        defer { h.close() }
        let oracle = Oracle(cell.textBlock)
        let r = (text as NSString).range(of: word)
        let first = oracle.box(r.location), last = oracle.box(NSMaxRange(r) - 1)
        let runLeftToRight = fixture != "en-hebrew"
        // The run's order on screen, from TextKit's own boxes.
        try #require(runLeftToRight ? first.minX < last.minX : first.minX > last.minX, "\(first) \(last)")
        try #require(abs(first.midY - last.midY) < 1, "the word is cut across lines")
        let anchors = try #require(cell.textBlock.edgeAnchors(for: r.location..<NSMaxRange(r)))
        let o = TextBlockView.inkOutset
        let start = (runLeftToRight ? first.minX : first.maxX) + o
        let end = (runLeftToRight ? last.maxX : last.minX) + o
        #expect(anchors.start.x == start, "\(fixture) start: \(anchors.start.x) vs \(start)")
        #expect(anchors.end.x == end, "\(fixture) end: \(anchors.end.x) vs \(end)")
    }

    // MARK: Fix round 1: the drawn highlight

    /// The colour of the pixel at `p` (the view's coordinates) as the view's layer tree draws it now.
    static func pixel(_ view: UIView, _ p: CGPoint) -> (r: Int, g: Int, b: Int, a: Int) {
        var data = [UInt8](repeating: 0, count: 4)
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        data.withUnsafeMutableBytes { bytes in
            let context = CGContext(
                data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            // UIKit's top-left origin, the pixel at `p` on the bitmap's one pixel.
            context.translateBy(x: 0, y: 1)
            context.scaleBy(x: 1, y: -1)
            context.translateBy(x: -floor(p.x), y: -floor(p.y))
            view.layer.render(in: context)
        }
        return (Int(data[0]), Int(data[1]), Int(data[2]), Int(data[3]))
    }

    static func rgb(_ c: UIColor) -> (r: Int, g: Int, b: Int) {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getRed(&r, green: &g, blue: &b, alpha: &a)
        return (Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()))
    }

    static func isColour(_ p: (r: Int, g: Int, b: Int, a: Int), _ c: UIColor) -> Bool {
        let e = rgb(c)
        return p.a > 250 && abs(p.r - e.r) <= 3 && abs(p.g - e.g) <= 3 && abs(p.b - e.b) <= 3
    }

    /// A point inside the character's box near its top (above the letters' ink), in the view's coordinates.
    static func backgroundPoint(_ oracle: Oracle, _ i: Int) -> CGPoint {
        let box = oracle.box(i)
        return CGPoint(x: box.midX + TextBlockView.inkOutset, y: box.minY + 2 + TextBlockView.inkOutset)
    }

    @Test("the highlight is drawn: accentSoft behind the selected word, nothing behind the next one; gone once removed")
    func drawnHighlight() async throws {
        let text = Setting.natural.text
        let (h, cell, _) = await Self.open([text], appearance: Setting.natural.appearance)
        defer { h.close() }
        let oracle = Oracle(cell.textBlock)
        let words = Self.words(text)
        let (selected, other) = (words[3], words[5])
        let block = cell.textBlock
        let inside = Self.backgroundPoint(oracle, selected.lowerBound + 1)
        let outside = Self.backgroundPoint(oracle, other.lowerBound + 1)
        try #require(Self.pixel(block, inside).a == 0, "drawn before: \(Self.pixel(block, inside))")
        cell.setSelection(selected, palette: .PAPER)
        h.layout()
        let soft = ReaderPalette.of(.PAPER).accentSoft
        #expect(Self.isColour(Self.pixel(block, inside), soft), "inside: \(Self.pixel(block, inside))")
        #expect(Self.pixel(block, outside).a == 0, "outside: \(Self.pixel(block, outside))")
        cell.setSelection(nil, palette: .PAPER)
        h.layout()
        #expect(Self.pixel(block, inside).a == 0, "removed: \(Self.pixel(block, inside))")
    }

    @Test("in a banded paragraph the band far down draws the highlight of its word and loses it when removed")
    func drawnHighlightInBand() async throws {
        let text = String(repeating: "The river ran slowly past the mill while the daughter watched. ", count: 120) + "Last word."
        let (h, cell, content) = await Self.open([text, "Next."])
        defer { h.close() }
        let block = cell.textBlock
        try #require(block.isBanded)
        let oracle = Oracle(block)
        let last = Self.words(text).last!
        let point = Self.backgroundPoint(oracle, last.lowerBound + 1)
        try #require(point.y > TextBlockView.bandedAbove)
        // Bring the end of the paragraph on screen: its band exists.
        let row = content.index.itemIndexOf(chapter: 0, paragraph: 0)
        let rowTop = try #require(h.controller.frame(of: row)).minY
        h.list.contentOffset.y = rowTop + block.frame.minY + point.y - 200
        h.layout()
        let band = Int(point.y / TextBlockView.bandHeight)
        let slice = try #require(block.slices[band], "band \(band) of \(block.slices.keys.sorted())")
        let inSlice = block.convert(point, to: slice)
        try #require(Self.pixel(slice, inSlice).a == 0)
        cell.setSelection(last, palette: .NIGHT)
        h.layout()
        #expect(Self.isColour(Self.pixel(slice, inSlice), ReaderPalette.of(.NIGHT).accentSoft), "\(Self.pixel(slice, inSlice))")
        cell.setSelection(nil, palette: .NIGHT)
        h.layout()
        #expect(Self.pixel(slice, inSlice).a == 0, "removed: \(Self.pixel(slice, inSlice))")
    }

    // MARK: Fix round 1: unchanged selection, and the cost of a change

    @Test("the same range in the same palette again edits nothing: the storage is not touched")
    func sameSelectionAgain() async {
        let (h, cell, _) = await Self.open([Setting.natural.text])
        defer { h.close() }
        let block = cell.textBlock
        cell.setSelection(4..<9, palette: .PAPER)
        let edits = EditCounter(block)
        cell.setSelection(4..<9, palette: .PAPER)
        block.setHighlight(4..<9, palette: .PAPER)
        #expect(edits.count == 0)
        cell.setSelection(4..<9, palette: .SEPIA)
        #expect(edits.count == 1)
        #expect(block.attributedText.attribute(.backgroundColor, at: 5, effectiveRange: nil) as? UIColor == ReaderPalette.of(.SEPIA).accentSoft)
        cell.setSelection(10..<14, palette: .SEPIA)
        #expect(edits.count == 2)
    }

    /// Counts the edits of a text view's storage (through `NSTextStorage`'s notification).
    @MainActor
    final class EditCounter {
        private(set) var count = 0
        nonisolated(unsafe) private var token: NSObjectProtocol?

        init(_ view: TextBlockView) {
            token = NotificationCenter.default.addObserver(
                forName: NSTextStorage.didProcessEditingNotification, object: view.storageForTests, queue: nil
            ) { [weak self] _ in MainActor.assumeIsolated { self?.count += 1 } }
        }

        deinit { if let token { NotificationCenter.default.removeObserver(token) } }
    }

    @Test("timing (opt-in, TEST_RUNNER_MIRROLIT_TIMING=1): one highlight change on a 50,000-character paragraph (and a 600-character one), layout, handles and drawing included",
          .enabled(if: ProcessInfo.processInfo.environment["MIRROLIT_TIMING"] == "1"),
          arguments: ["one column", "two columns", "one column, 600 characters"])
    func highlightChangeTiming(_ layout: String) async throws {
        let length = layout.hasSuffix("600 characters") ? 600 : 50_000
        var text = ""
        while (text as NSString).length < length {
            text += "The river ran slowly past the mill, and the miller's daughter watched the water carry leaves. "
        }
        let (h, cell, _) = await Self.open([text, "Next."], translation: layout == "two columns")
        defer { h.close() }
        try #require((text as NSString).length >= length)
        let words = Self.words(text)
        let ranges = [words[2], words[3]]
        cell.setSelection(ranges[0], palette: .PAPER)
        h.layout()
        var whole: [Double] = [], select: [Double] = []
        let clock = ContinuousClock()
        for i in 0..<25 {
            let start = clock.now
            cell.setSelection(ranges[(i + 1) % 2], palette: .PAPER)
            let afterSelect = clock.now
            h.layout()
            let end = clock.now
            select.append(Self.milliseconds(afterSelect - start))
            whole.append(Self.milliseconds(end - start))
        }
        func median(_ v: [Double]) -> Double { v.sorted()[v.count / 2] }
        print("TIMING \(layout): setSelection median \(median(select)) ms, with layout and drawing median \(median(whole)) ms, all \(whole.map { ($0 * 10).rounded() / 10 })")
    }

    static func milliseconds(_ d: Duration) -> Double {
        Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
    }
}

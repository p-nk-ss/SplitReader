import MirrolitCore
import UIKit

/// One paragraph drawn with TextKit 1: one `NSLayoutManager` measures it and draws it, so the
/// measured height is the drawn height (FINDINGS "Decision"). A selected word is a highlight in colour
/// only (`setHighlight`), never anything that changes a line break; the point ↔ character geometry for
/// it is in the extension below.
///
/// The view is larger than its text by `inkOutset` on every side, and its text is drawn that far
/// in: ink outside the laid-out box (a descender under the last line at a tight line height, an
/// accent over the first, an italic's overhang) would otherwise be cut by the backing store, which
/// is the size of the drawing view whatever `clipsToBounds` says. The owner places the view with
/// `frame(forText:)`, so the text sits exactly where the layout rules put it.
///
/// The view itself draws nothing (it has no backing store); `TextSliceView`s draw it. A paragraph up
/// to `bandedAbove` tall has one slice covering it. A taller one is drawn in bands `bandHeight`
/// tall, and only the bands that meet the enclosing list's visible bounds, plus one band on each
/// side, exist: a backing store as tall as a 50,000-character paragraph would take hundreds of MB.
/// The bands follow the list through `updateBands()`, called from this view's layout and by the
/// list after each of its layout passes (any change of its bounds, by a scroll or by code).
///
/// Justified text in a column of a two-column row (`isColumn`) is justified only when the column is at
/// least `justifyMinEm` ems wide (controller ruling R11): in a narrower one TextKit 1 spreads a short
/// line's letters, not only its word spaces, so the column falls back to the natural alignment. The
/// text of a one-column row is always justified, as in 1C (ruling R11a). Decided per view from
/// `isColumn`, its own width and the text's font size whenever any of them changes; line breaking does
/// not depend on it (TextKit 1 breaks the lines first, then justifies them), so the measured height is
/// the same either way.
final class TextBlockView: UIView {
    static let inkOutset: CGFloat = 4
    /// The narrowest column, in ems of the body font, whose text is justified (ruling R11).
    nonisolated static let justifyMinEm: CGFloat = 18
    /// A paragraph view taller than this is drawn in bands.
    static let bandedAbove: CGFloat = 1_024
    static let bandHeight: CGFloat = 512

    private let storage = NSTextStorage()
    private let layout = NSLayoutManager()
    private let container = NSTextContainer(size: .zero)
    /// The slices that exist, by band index (one, index 0, when not banded).
    private(set) var slices: [Int: TextSliceView] = [:]
    /// The paragraph as given to `set(_:)`, before any highlight: what a removed highlight restores.
    private var plain = NSAttributedString()
    /// The highlighted range (UTF-16), nil when none; `set(_:)` drops it.
    private(set) var highlight: Range<Int>?
    /// The palette the highlight is drawn in.
    private var highlightPalette: ReaderThemeKey?
    /// Whether the text as set asks for justification, and its font size (the em of R11).
    private var asksJustified = false
    private var fontSize: CGFloat = 0
    /// The view is a column of a two-column row: only then does R11's threshold apply (ruling R11a).
    /// Set by its cell on every configure.
    var isColumn = false {
        didSet {
            guard isColumn != oldValue else { return }
            applyAlignment()
            redrawSlices()
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        layout.usesFontLeading = true
        storage.addLayoutManager(layout)
        backgroundColor = .clear
        isOpaque = false
        clipsToBounds = false
        isAccessibilityElement = true
        accessibilityTraits = .staticText
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The paragraph to draw; its plain text is the accessibility label. Drops the highlight (the
    /// owner applies it again).
    func set(_ text: NSAttributedString) {
        plain = NSAttributedString(attributedString: text)
        highlight = nil
        highlightPalette = nil
        storage.setAttributedString(text)
        accessibilityLabel = text.string
        let style = text.length > 0 ? text.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle : nil
        asksJustified = style?.alignment == .justified
        fontSize = (text.length > 0 ? text.attribute(.font, at: 0, effectiveRange: nil) as? UIFont : nil)?.pointSize ?? 0
        applyAlignment()
        redrawSlices()
    }

    /// Ruling R11: whether text in a column `width` points wide, set in a `fontSize` point font, is
    /// justified (when the appearance asks for it): at least `justifyMinEm` ems.
    nonisolated static func justifies(width: CGFloat, fontSize: CGFloat) -> Bool {
        fontSize > 0 && width >= justifyMinEm * fontSize
    }

    /// Justified or natural by R11 and R11a, when the text asks for justification; nothing until the
    /// view has a width.
    private func applyAlignment() {
        let width = container.size.width
        guard asksJustified, width > 0, storage.length > 0 else { return }
        let wanted: NSTextAlignment = !isColumn || Self.justifies(width: width, fontSize: fontSize) ? .justified : .natural
        let all = NSRange(location: 0, length: storage.length)
        var changes: [(NSRange, NSParagraphStyle)] = []
        storage.enumerateAttribute(.paragraphStyle, in: all) { value, range, _ in
            guard let style = value as? NSParagraphStyle, style.alignment != wanted,
                  let changed = style.mutableCopy() as? NSMutableParagraphStyle else { return }
            changed.alignment = wanted
            changes.append((range, changed))
        }
        guard !changes.isEmpty else { return }
        storage.beginEditing()
        for (range, style) in changes { storage.addAttribute(.paragraphStyle, value: style, range: range) }
        storage.endEditing()
    }

    /// The height of the text laid out at `width`, rounded up to a whole point.
    func height(forWidth width: CGFloat) -> CGFloat {
        setTextWidth(width)
        layout.ensureLayout(for: container)
        return ceil(layout.usedRect(for: container).height)
    }

    /// The view's frame for text laid out in `textFrame`.
    static func frame(forText textFrame: CGRect) -> CGRect {
        textFrame.insetBy(dx: -inkOutset, dy: -inkOutset)
    }

    /// The text's own box, in the superview's coordinates.
    var textFrame: CGRect {
        frame.insetBy(dx: Self.inkOutset, dy: Self.inkOutset)
    }

    /// Whether the paragraph is drawn in bands.
    var isBanded: Bool { bounds.height > Self.bandedAbove }

    override func layoutSubviews() {
        super.layoutSubviews()
        setTextWidth(max(0, bounds.width - 2 * Self.inkOutset))
        updateBands()
    }

    /// Makes the slices that should exist now exist, in place, and removes the others.
    func updateBands() {
        let height = bounds.height
        guard height > 0, bounds.width > 0 else {
            slices.values.forEach { $0.removeFromSuperview() }
            slices.removeAll()
            return
        }
        let band = isBanded ? Self.bandHeight : height
        let count = Int((height / band).rounded(.up))
        var wanted = 0..<count
        if isBanded, let list = enclosingScrollView() {
            let visible = list.convert(list.bounds, to: self).insetBy(dx: 0, dy: -band)
            let first = max(0, Int((visible.minY / band).rounded(.down)))
            let end = min(count, Int((visible.maxY / band).rounded(.up)))
            wanted = first < end ? first..<end : 0..<0
        }
        for (index, slice) in slices where !wanted.contains(index) {
            slice.removeFromSuperview()
            slices[index] = nil
        }
        for index in wanted {
            let frame = CGRect(
                x: 0, y: CGFloat(index) * band, width: bounds.width, height: min(band, height - CGFloat(index) * band))
            let slice = slices[index] ?? {
                let slice = TextSliceView(owner: self)
                addSubview(slice)
                slices[index] = slice
                return slice
            }()
            if slice.frame != frame {
                slice.frame = frame
                slice.setNeedsDisplay()
            }
        }
    }

    private func enclosingScrollView() -> UIScrollView? {
        var view = superview
        while let v = view, !(v is UIScrollView) { view = v.superview }
        return view as? UIScrollView
    }

    private func setTextWidth(_ width: CGFloat) {
        guard container.size.width != width else { return }
        container.size = CGSize(width: width, height: .greatestFiniteMagnitude)
        applyAlignment()
        redrawSlices()
    }

    private func redrawSlices() {
        slices.values.forEach { $0.setNeedsDisplay() }
    }

    /// The storage itself (tests count its edits).
    var storageForTests: NSTextStorage { storage }

    /// The paragraph as set (tests read its attributes back).
    var attributedText: NSAttributedString {
        NSAttributedString(attributedString: storage)
    }

    /// Draws the lines that meet `rect` (in the current context's coordinates), and those whose
    /// ink may reach into it (within `inkOutset`), with the text's top-left corner at `origin`.
    func drawText(in rect: CGRect, at origin: CGPoint) {
        let visible = rect.offsetBy(dx: -origin.x, dy: -origin.y).insetBy(dx: 0, dy: -Self.inkOutset)
        let range = layout.glyphRange(forBoundingRect: visible, in: container)
        guard range.length > 0 else { return }
        layout.drawBackground(forGlyphRange: range, at: origin)
        layout.drawGlyphs(forGlyphRange: range, at: origin)
    }
}

// MARK: - Selection geometry and the highlight (Plan 2D)

/// Points are in the view's coordinates (the text starts at `inkOutset`, `inkOutset`); offsets are
/// UTF-16, as `NSLayoutManager`'s. Glyphs and characters are converted only through the layout
/// manager: hyphenation inserts a hyphen glyph that has no character.
extension TextBlockView {
    /// The UTF-16 index of the character under `point` — the start of its whole character (a surrogate
    /// pair, a letter with its combining marks); nil outside every line's ink (the first-line indent,
    /// the gap after a short last line, above or below the text). A glyph's box is half-open: a point
    /// on the edge two glyphs share is the right-hand glyph's; a point between two boxes is the
    /// nearer glyph's. The hyphen hyphenation inserts reads as the letter before it.
    func characterIndex(at point: CGPoint) -> Int? {
        guard layOutForQuery() else { return nil }
        let p = CGPoint(x: point.x - Self.inkOutset, y: point.y - Self.inkOutset)
        let glyph = layout.glyphIndex(for: p, in: container)
        guard glyph < layout.numberOfGlyphs else { return nil }
        var lineGlyphs = NSRange()
        let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &lineGlyphs)
        guard p.y >= line.minY, p.y < line.maxY else { return nil }
        // The glyph whose box holds the point, by each glyph's own box: `glyphIndex(for:)` and
        // `boundingRect` answer wrong in a right-to-left line (measured: one glyph off).
        guard let nearest = nearestGlyph(onLine: lineGlyphs, x: p.x), p.x >= nearest.ink.minX,
              p.x < nearest.ink.maxX, let index = character(ofGlyph: nearest.glyph) else {
            return nil
        }
        // Defensive only, and no test can break it: TextKit already maps a cluster's glyphs to the
        // cluster's first character (an emoji, e + U+0301 and Devanagari "कि" measured). Kept so that
        // the answer is a whole character's start whatever a font's glyph mapping does.
        return (storage.string as NSString).rangeOfComposedCharacterSequence(at: index).location
    }

    /// The paragraph's text as shown (the UTF-16 offsets are this string's).
    var text: String { storage.string }

    /// The caret (a UTF-16 boundary between whole characters) nearest `point`, for a dragged handle
    /// (Kotlin `getOffsetForPosition`): the line under `point` — above the text, below it or in the
    /// paragraph spacing, the nearest line — and on it the glyph nearest in x; the caret before that
    /// character when `point` is in its leading half (the left half in a left-to-right run, the right
    /// half in a right-to-left one), after it otherwise. Past either end of a line (the indent, the
    /// margin, the gap after a short line) that is the line's end — before its trailing spaces. Nil
    /// only with no text.
    func caretIndex(nearest point: CGPoint) -> Int? {
        guard layOutForQuery(), layout.numberOfGlyphs > 0 else { return nil }
        let p = CGPoint(x: point.x - Self.inkOutset, y: point.y - Self.inkOutset)
        // Off every line `glyphIndex(for:)` answers the nearest line's glyph (seen above and below).
        let glyph = min(layout.glyphIndex(for: p, in: container), layout.numberOfGlyphs - 1)
        var lineGlyphs = NSRange()
        layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &lineGlyphs)
        guard let nearest = nearestGlyph(onLine: lineGlyphs, x: p.x) else { return nil }
        let text = storage.string as NSString
        let chars = layout.characterRange(
            forGlyphRange: NSRange(location: nearest.glyph, length: 1), actualGlyphRange: nil)
        // The hyphen hyphenation inserts has no character: it stands after the letter before it.
        guard chars.length > 0 else { return min(chars.location, text.length) }
        let whole = text.rangeOfComposedCharacterSequences(for: chars)
        var level: UInt8 = 0
        _ = layout.getGlyphs(
            in: NSRange(location: nearest.glyph, length: 1), glyphs: nil, properties: nil, characterIndexes: nil,
            bidiLevels: &level)
        let leading = level % 2 == 1 ? p.x >= nearest.box.midX : p.x < nearest.box.midX
        if leading { return whole.location }
        var caret = NSMaxRange(whole)
        let lineChars = layout.characterRange(forGlyphRange: lineGlyphs, actualGlyphRange: nil)
        if caret >= NSMaxRange(lineChars) {
            while caret > lineChars.location, Self.isSpace(text.character(at: caret - 1)) { caret -= 1 }
        }
        return caret
    }

    private static func isSpace(_ unit: unichar) -> Bool {
        Unicode.Scalar(unit).map { $0.properties.isWhitespace } ?? false
    }

    /// The glyph of a line (`lineGlyphs`) whose box holds `x` (text coordinates; a box is half-open),
    /// else the nearest one, with its box and the union of the line's glyph boxes; nil for a line with
    /// no ink. Each glyph's own box: `glyphIndex(for:)` and `boundingRect` answer wrong in a
    /// right-to-left line (measured: one glyph off).
    private func nearestGlyph(onLine lineGlyphs: NSRange, x: CGFloat) -> (glyph: Int, box: CGRect, ink: CGRect)? {
        var ink = CGRect.null
        var nearest: (glyph: Int, box: CGRect, distance: CGFloat)?
        for g in lineGlyphs.location..<NSMaxRange(lineGlyphs) {
            let box = rect(ofGlyphs: NSRange(location: g, length: 1))
            guard !box.isNull, box.width > 0 else { continue }
            ink = ink.union(box)
            // Inside the half-open box first; otherwise the distance to it.
            let distance = x >= box.minX && x < box.maxX ? -1 : x < box.minX ? box.minX - x : x - box.maxX
            if nearest == nil || distance < nearest!.distance { nearest = (g, box, distance) }
        }
        return nearest.map { ($0.glyph, $0.box, ink) }
    }

    /// Where a selection of `range` starts and ends: the bottom of the line of its first character at
    /// that character's leading edge, and the bottom of the line of its last character at that
    /// character's trailing edge — left and right in a left-to-right run, mirrored in a right-to-left
    /// one (the edge glyph's own bidi level, not the paragraph's direction: a number or a Latin name in
    /// Hebrew text runs left to right). Whole characters (a surrogate pair or a combining sequence at an end counts
    /// as one). Nil for an empty range or one outside the text.
    func edgeAnchors(for range: Range<Int>) -> (start: CGPoint, end: CGPoint)? {
        edges(of: range) { $0.maxY }
    }

    /// `edgeAnchors` raised to the middle of each end's line: the point whose nearest caret
    /// (`caretIndex(nearest:)`) is that end — where a dragged handle reads its end from.
    func edgeCarets(for range: Range<Int>) -> (start: CGPoint, end: CGPoint)? {
        edges(of: range) { $0.midY }
    }

    /// The range's two outer edges at the height `y` picks from each end's line fragment.
    private func edges(of range: Range<Int>, y: (CGRect) -> CGFloat) -> (start: CGPoint, end: CGPoint)? {
        guard let range = validRange(range), layOutForQuery() else { return nil }
        let text = storage.string as NSString
        let first = text.rangeOfComposedCharacterSequence(at: range.lowerBound)
        let last = text.rangeOfComposedCharacterSequence(at: range.upperBound - 1)
        guard let a = box(of: first), let b = box(of: last) else { return nil }
        let start = CGPoint(x: a.rightToLeft ? a.glyphs.maxX : a.glyphs.minX, y: y(a.line))
        let end = CGPoint(x: b.rightToLeft ? b.glyphs.minX : b.glyphs.maxX, y: y(b.line))
        return (start.offsetBy(Self.inkOutset), end.offsetBy(Self.inkOutset))
    }

    /// Android's selected span (ReaderPane.kt:814-850): `accentSoft` behind the range, the text in
    /// `accent`, its first and last characters underlined. Nil (or an empty range, or one outside the
    /// text) removes it. Colour only: nothing that changes a glyph's size, so no line break and no
    /// height changes. `set(_:)` drops it. The same range in the same palette again changes nothing
    /// (every edit of the storage makes TextKit lay the paragraph out again).
    func setHighlight(_ range: Range<Int>?, palette: ReaderThemeKey) {
        let wanted = range.flatMap(validRange)
        guard wanted != nil || highlight != nil else { return }
        guard wanted != highlight || (wanted != nil && palette != highlightPalette) else { return }
        let colours = ReaderPalette.of(palette)
        storage.beginEditing()
        if let old = highlight { removeHighlight(old) }
        if let wanted {
            let all = NSRange(location: wanted.lowerBound, length: wanted.count)
            storage.addAttributes([.backgroundColor: colours.accentSoft, .foregroundColor: colours.accent], range: all)
            let text = storage.string as NSString
            let first = text.rangeOfComposedCharacterSequence(at: wanted.lowerBound)
            let last = text.rangeOfComposedCharacterSequence(at: wanted.upperBound - 1)
            for edge in [first, last] {
                storage.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: edge)
            }
        }
        storage.endEditing()
        highlight = wanted
        highlightPalette = wanted == nil ? nil : palette
        redrawSlices()
    }

    /// Every line's fragment rect and glyph range, in text coordinates, laid out at the view's width
    /// (tests: a highlight must leave them as they were).
    var lineFragments: [(rect: CGRect, glyphs: NSRange)] {
        guard layOutForQuery() else { return [] }
        var lines: [(CGRect, NSRange)] = []
        layout.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: layout.numberOfGlyphs)) {
            rect, _, _, glyphs, _ in lines.append((rect, glyphs))
        }
        return lines
    }

    /// The three attributes the highlight sets back to the paragraph's own over `range`.
    private func removeHighlight(_ range: Range<Int>) {
        let r = NSRange(location: range.lowerBound, length: range.count)
        for key in [NSAttributedString.Key.backgroundColor, .underlineStyle, .foregroundColor] {
            storage.removeAttribute(key, range: r)
            plain.enumerateAttribute(key, in: r) { value, sub, _ in
                if let value { storage.addAttribute(key, value: value, range: sub) }
            }
        }
    }

    private func validRange(_ range: Range<Int>) -> Range<Int>? {
        range.lowerBound >= 0 && range.upperBound <= storage.length && !range.isEmpty ? range : nil
    }

    /// The text laid out at the view's own width (when it has one); false when there is nothing to ask.
    private func layOutForQuery() -> Bool {
        if bounds.width > 0 { setTextWidth(max(0, bounds.width - 2 * Self.inkOutset)) }
        guard container.size.width > 0, storage.length > 0 else { return false }
        layout.ensureLayout(for: container)
        return true
    }

    /// The character a glyph shows; for a glyph with none (the hyphen hyphenation inserts at a line's
    /// end), the character before it — the end of the word it splits.
    private func character(ofGlyph glyph: Int) -> Int? {
        let chars = layout.characterRange(forGlyphRange: NSRange(location: glyph, length: 1), actualGlyphRange: nil)
        let index = chars.length > 0 ? chars.location : chars.location - 1
        return storage.length > 0 ? min(max(0, index), storage.length - 1) : nil
    }

    /// The glyphs' box of a character range, the fragment of the line it is on (text coordinates),
    /// and whether its first glyph runs right to left (an odd bidi level).
    private func box(of characters: NSRange) -> (glyphs: CGRect, line: CGRect, rightToLeft: Bool)? {
        let glyphs = layout.glyphRange(forCharacterRange: characters, actualCharacterRange: nil)
        guard glyphs.length > 0, glyphs.location < layout.numberOfGlyphs else { return nil }
        let rect = rect(ofGlyphs: glyphs)
        guard !rect.isNull else { return nil }
        let line = layout.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
        var level: UInt8 = 0
        _ = layout.getGlyphs(
            in: NSRange(location: glyphs.location, length: 1), glyphs: nil, properties: nil, characterIndexes: nil,
            bidiLevels: &level)
        return (rect, line, level % 2 == 1)
    }

    /// The box `glyphs` take on their line (one line's glyphs), as a selection of them would be
    /// drawn: right in a right-to-left run, unlike `boundingRect(forGlyphRange:)`.
    private func rect(ofGlyphs glyphs: NSRange) -> CGRect {
        var union = CGRect.null
        layout.enumerateEnclosingRects(
            forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: container
        ) { rect, _ in union = union.union(rect) }
        return union
    }
}

private extension CGPoint {
    func offsetBy(_ d: CGFloat) -> CGPoint { CGPoint(x: x + d, y: y + d) }
}

/// One drawn part of a `TextBlockView`: the whole paragraph, or one band of a tall one. Its backing
/// store is its own size; it draws its owner's text shifted to its place.
final class TextSliceView: UIView {
    private unowned let owner: TextBlockView

    init(owner: TextBlockView) {
        self.owner = owner
        super.init(frame: .zero)
        backgroundColor = .clear
        isOpaque = false
        contentMode = .redraw
        isUserInteractionEnabled = false
        isAccessibilityElement = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func draw(_ rect: CGRect) {
        owner.drawText(in: rect, at: CGPoint(x: TextBlockView.inkOutset, y: TextBlockView.inkOutset - frame.minY))
    }
}

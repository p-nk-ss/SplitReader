import UIKit

/// One paragraph drawn with TextKit 1: one `NSLayoutManager` measures it and draws it, so the
/// measured height is the drawn height (FINDINGS "Decision"). No selection in 1C.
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

    /// The paragraph to draw; its plain text is the accessibility label.
    func set(_ text: NSAttributedString) {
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

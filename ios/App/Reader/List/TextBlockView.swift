import UIKit

/// One paragraph drawn with TextKit 1: one `NSLayoutManager` measures it and draws it, so the
/// measured height is the drawn height (FINDINGS "Decision"). No selection in 1C.
///
/// The view is larger than its text by `inkOutset` on every side, and draws the text that far in:
/// ink outside the laid-out box (a descender under the last line at a tight line height, an accent
/// over the first, an italic's overhang) would otherwise be cut by the view's backing store, which
/// is the size of its bounds whatever `clipsToBounds` says. The owner places the view with
/// `frame(forText:)`, so the text sits exactly where the layout rules put it.
final class TextBlockView: UIView {
    static let inkOutset: CGFloat = 4

    private let storage = NSTextStorage()
    private let layout = NSLayoutManager()
    private let container = NSTextContainer(size: .zero)

    override init(frame: CGRect) {
        super.init(frame: frame)
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        layout.usesFontLeading = true
        storage.addLayoutManager(layout)
        backgroundColor = .clear
        isOpaque = false
        clipsToBounds = false
        contentMode = .redraw
        isAccessibilityElement = true
        accessibilityTraits = .staticText
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The paragraph to draw; its plain text is the accessibility label.
    func set(_ text: NSAttributedString) {
        storage.setAttributedString(text)
        accessibilityLabel = text.string
        setNeedsDisplay()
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

    override func layoutSubviews() {
        super.layoutSubviews()
        setTextWidth(max(0, bounds.width - 2 * Self.inkOutset))
    }

    private func setTextWidth(_ width: CGFloat) {
        guard container.size.width != width else { return }
        container.size = CGSize(width: width, height: .greatestFiniteMagnitude)
        setNeedsDisplay()
    }

    /// The paragraph as set (tests read its attributes back).
    var attributedText: NSAttributedString {
        NSAttributedString(attributedString: storage)
    }

    override func draw(_ rect: CGRect) {
        drawText(in: rect, at: CGPoint(x: Self.inkOutset, y: Self.inkOutset))
    }

    /// Draws the lines that meet `rect` (in the current context's coordinates) with the text's
    /// top-left corner at `origin`.
    func drawText(in rect: CGRect, at origin: CGPoint) {
        let visible = rect.offsetBy(dx: -origin.x, dy: -origin.y)
        let range = layout.glyphRange(forBoundingRect: visible, in: container)
        guard range.length > 0 else { return }
        layout.drawBackground(forGlyphRange: range, at: origin)
        layout.drawGlyphs(forGlyphRange: range, at: origin)
    }
}

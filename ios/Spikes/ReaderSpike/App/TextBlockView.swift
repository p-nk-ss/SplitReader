import UIKit
import CoreText

enum Typography {
    static let font = UIFont(name: "Georgia", size: 18) ?? .systemFont(ofSize: 18)
    static let placeholderColor = UIColor.tertiaryLabel

    static func attributed(_ text: String, placeholder: Bool = false) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.alignment = placeholder ? .natural : .justified
        style.hyphenationFactor = 1
        style.firstLineHeadIndent = placeholder ? 0 : 24
        style.lineHeightMultiple = 1.4
        return NSAttributedString(string: text, attributes: [
            .font: font,
            .paragraphStyle: style,
            .foregroundColor: placeholder ? placeholderColor : UIColor.label,
            NSAttributedString.Key(kCTLanguageAttributeName as String): "en",
        ])
    }
}

/// One paragraph drawn with TextKit 1 (NSLayoutManager): justified, hyphenated. The same layout
/// manager measures, draws and hit-tests, so the measured height is the drawn height.
final class TextBlockView: UIView {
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
        contentMode = .redraw
        isAccessibilityElement = true
    }
    required init?(coder: NSCoder) { fatalError() }

    func set(_ text: NSAttributedString) {
        storage.setAttributedString(text)
        setNeedsDisplay()
    }

    func height(forWidth width: CGFloat) -> CGFloat {
        container.size = CGSize(width: width, height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        return ceil(layout.usedRect(for: container).height)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if container.size.width != bounds.width {
            container.size = CGSize(width: bounds.width, height: .greatestFiniteMagnitude)
            setNeedsDisplay()
        }
    }

    override func draw(_ rect: CGRect) {
        let range = layout.glyphRange(for: container)
        layout.drawBackground(forGlyphRange: range, at: .zero)
        layout.drawGlyphs(forGlyphRange: range, at: .zero)
    }

    /// The word under `point`, or nil when the point is not on a line's text.
    func word(at point: CGPoint) -> String? {
        guard storage.length > 0 else { return nil }
        let glyph = layout.glyphIndex(for: point, in: container)
        let used = layout.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
        guard used.insetBy(dx: -2, dy: 0).contains(point) else { return nil }
        let char = layout.characterIndexForGlyph(at: glyph)
        let text = storage.string as NSString
        let letters = CharacterSet.letters
        func isLetter(_ i: Int) -> Bool {
            guard i >= 0, i < text.length, let s = UnicodeScalar(text.character(at: i)) else { return false }
            return letters.contains(s)
        }
        var i = char
        if !isLetter(i) { i -= 1 }   // a space or full stop: the word to its left
        guard isLetter(i) else { return nil }
        var start = i, end = i
        while isLetter(start - 1) { start -= 1 }
        while isLetter(end + 1) { end += 1 }
        let range = NSRange(location: start, length: end - start + 1)
        highlight(range)
        return text.substring(with: range)
    }

    private func highlight(_ range: NSRange) {
        storage.removeAttribute(.backgroundColor, range: NSRange(location: 0, length: storage.length))
        storage.addAttribute(.backgroundColor, value: UIColor.systemYellow.withAlphaComponent(0.5), range: range)
        setNeedsDisplay()
    }
}

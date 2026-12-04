import UIKit

/// One paragraph (Android `ParagraphItem` in one column, ReaderPane.kt:469-493): the text between
/// the page margins, then the paragraph spacing under it.
final class ParagraphCell: ReaderRowCell {
    static let reuseIdentifier = "paragraph"

    let textBlock = TextBlockView()
    private var margin: CGFloat = 0
    private var spacing: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.addSubview(textBlock)
    }

    func configure(text: NSAttributedString, margin: CGFloat, spacing: CGFloat, chapter: Int, paragraph: Int) {
        self.margin = margin
        self.spacing = spacing
        textBlock.set(text)
        textBlock.accessibilityIdentifier = "original_\(chapter)_\(paragraph)"
        setNeedsLayout()
    }

    private func textWidth(_ width: CGFloat) -> CGFloat {
        max(1, width - 2 * margin)
    }

    override func measure(width: CGFloat) -> CGFloat {
        textBlock.height(forWidth: textWidth(width)) + spacing
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = textWidth(bounds.width)
        let text = CGRect(x: margin, y: 0, width: width, height: textBlock.height(forWidth: width))
        textBlock.frame = TextBlockView.frame(forText: text)
    }
}

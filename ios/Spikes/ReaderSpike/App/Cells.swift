import UIKit

enum Metrics {
    static let margin: CGFloat = 16
    /// Gap between the two columns (12 pt each side of the divider).
    static let gutter: CGFloat = 24
    static let rowPadding: CGFloat = 8
    static let mastheadHeight: CGFloat = 120
}

/// Self-sizing: each cell computes its own height for the width the layout offers, with the same
/// TextKit objects that draw it.
class SizingCell: UICollectionViewCell {
    func height(forWidth width: CGFloat) -> CGFloat { 44 }

    override func preferredLayoutAttributesFitting(_ attributes: UICollectionViewLayoutAttributes)
        -> UICollectionViewLayoutAttributes {
        let fitted = attributes.copy() as! UICollectionViewLayoutAttributes
        fitted.size.height = height(forWidth: attributes.size.width)
        return fitted
    }
}

/// One paragraph: original alone (stacked original pane), translation alone (stacked translation
/// pane), or original | translation side by side; the row is as tall as the taller side.
final class ParagraphCell: SizingCell {
    static let id = "paragraph"
    let left = TextBlockView()
    let right = TextBlockView()
    var sideBySide = false
    private let divider = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.addSubview(left)
        contentView.addSubview(right)
        divider.backgroundColor = .separator
        contentView.addSubview(divider)
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(left l: NSAttributedString, right r: NSAttributedString?, id: String) {
        sideBySide = r != nil
        left.set(l)
        left.accessibilityIdentifier = id
        right.isHidden = r == nil
        divider.isHidden = r == nil
        if let r { right.set(r); right.accessibilityIdentifier = "t" + id.dropFirst() }
        setNeedsLayout()
    }

    private func columnWidth(_ width: CGFloat) -> CGFloat {
        sideBySide ? (width - 2 * Metrics.margin - Metrics.gutter) / 2 : width - 2 * Metrics.margin
    }

    override func height(forWidth width: CGFloat) -> CGFloat {
        let w = columnWidth(width)
        var h = left.height(forWidth: w)
        if sideBySide { h = max(h, right.height(forWidth: w)) }
        return h + 2 * Metrics.rowPadding
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = columnWidth(bounds.width)
        let hl = left.height(forWidth: w)
        left.frame = CGRect(x: Metrics.margin, y: Metrics.rowPadding, width: w, height: hl)
        if sideBySide {
            let hr = right.height(forWidth: w)
            right.frame = CGRect(x: Metrics.margin + w + Metrics.gutter, y: Metrics.rowPadding, width: w, height: hr)
            divider.frame = CGRect(x: Metrics.margin + w + Metrics.gutter / 2, y: 0, width: 1, height: bounds.height)
        }
        left.setNeedsDisplay(); right.setNeedsDisplay()
    }
}

final class MastheadCell: SizingCell {
    static let id = "masthead"
    private let label = UILabel()
    override init(frame: CGRect) {
        super.init(frame: frame)
        label.font = UIFont(name: "Georgia-Bold", size: 30) ?? .boldSystemFont(ofSize: 30)
        label.textAlignment = .center
        contentView.addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError() }
    func configure(chapter: Int) { label.text = "Chapter \(chapter + 1)" }
    override func height(forWidth width: CGFloat) -> CGFloat { Metrics.mastheadHeight }
    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = contentView.bounds
    }
}

/// A solid-colour picture: one image pixel = one point, capped by the page width.
final class PictureCell: SizingCell {
    static let id = "picture"
    private let box = UIView()
    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.addSubview(box)
    }
    required init?(coder: NSCoder) { fatalError() }
    func configure(seed: Int) {
        let hues: [UIColor] = [.systemTeal, .systemOrange, .systemIndigo, .systemPink, .systemGreen]
        box.backgroundColor = hues[seed % hues.count]
    }
    private func size(_ width: CGFloat) -> CGSize {
        let w = min(Book.pictureSize.width, width - 2 * Metrics.margin)
        return CGSize(width: w, height: (Book.pictureSize.height * w / Book.pictureSize.width).rounded())
    }
    override func height(forWidth width: CGFloat) -> CGFloat { size(width).height + 2 * Metrics.rowPadding }
    override func layoutSubviews() {
        super.layoutSubviews()
        let s = size(bounds.width)
        box.frame = CGRect(x: (bounds.width - s.width) / 2, y: Metrics.rowPadding, width: s.width, height: s.height)
    }
}

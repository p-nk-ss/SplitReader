import MirrolitCore
import UIKit

/// A reader row that sizes itself: the list offers a width, the cell answers its height for it,
/// measured with the objects that draw it (FINDINGS "Decision"), from what it was last configured
/// with — never from the list's live data. When the cell has `heights`, the answer is cached per
/// (row, width, drawn variant) there, so a re-layout at the same width does not measure again.
class ReaderRowCell: UICollectionViewCell {
    private(set) var row: ReaderRow = .endPadding
    private weak var heights: RowHeights?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        clipsToBounds = false
        contentView.clipsToBounds = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The row this cell shows, and the cache its height goes to (nil: measured every time).
    func bind(_ row: ReaderRow, heights: RowHeights?) {
        self.row = row
        self.heights = heights
    }

    /// The row's height at `width`. Subclasses measure.
    func measure(width: CGFloat) -> CGFloat { 0 }

    /// What the cell draws besides its row, as far as its height depends on it (a paragraph's
    /// translation column); part of the cached height's key, so a height measured for other content
    /// is never answered. 0 for a cell whose drawing is its row alone.
    var heightVariant: Int { 0 }

    final func height(forWidth width: CGFloat) -> CGFloat {
        guard let heights else { return measure(width: width) }
        return heights.height(row, width: width, variant: heightVariant) { measure(width: width) }
    }

    override func preferredLayoutAttributesFitting(
        _ attributes: UICollectionViewLayoutAttributes
    ) -> UICollectionViewLayoutAttributes {
        let fitted = attributes.copy() as! UICollectionViewLayoutAttributes
        fitted.size.height = height(forWidth: attributes.size.width)
        return fitted
    }
}

/// Measured row heights per (row, width, drawn variant), for one layout style: the owner empties it
/// whenever anything a height depends on changes, other than the width and the variant, and drops a
/// row's heights when its content changes.
@MainActor
final class RowHeights {
    private struct Key: Hashable {
        let row: ReaderRow
        let width: CGFloat
        let variant: Int
    }

    private var values: [Key: CGFloat] = [:]
    /// How many heights were measured (not answered from the cache); for tests.
    private(set) var measurements = 0

    func height(_ row: ReaderRow, width: CGFloat, variant: Int = 0, measure: () -> CGFloat) -> CGFloat {
        let key = Key(row: row, width: width, variant: variant)
        if let value = values[key] { return value }
        measurements += 1
        let value = measure()
        values[key] = value
        return value
    }

    func removeAll() {
        values.removeAll()
    }

    /// Forgets the heights of `rows` at every width (their content changed; the next layout
    /// measures them), in one pass.
    func remove(_ rows: Set<ReaderRow>) {
        guard !rows.isEmpty else { return }
        values = values.filter { !rows.contains($0.key.row) }
    }
}

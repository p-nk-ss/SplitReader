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
    /// A row's height is kept per width and drawn variant.
    private struct Key: Hashable {
        let width: CGFloat
        let variant: Int
    }

    /// By row, so forgetting some rows touches only them.
    private var values: [ReaderRow: [Key: CGFloat]] = [:]
    /// How many heights were measured (not answered from the cache); for tests.
    private(set) var measurements = 0
    #if DEBUG
    /// How many times each kept (row, width, variant) was measured since it was last forgotten (tests;
    /// Debug only, like `measuredCounts`: they grow with every measurement).
    private var counts: [ReaderRow: [Key: Int]] = [:]
    #endif

    func height(_ row: ReaderRow, width: CGFloat, variant: Int = 0, measure: () -> CGFloat) -> CGFloat {
        let key = Key(width: width, variant: variant)
        if let value = values[row]?[key] { return value }
        measurements += 1
        #if DEBUG
        counts[row, default: [:]][key, default: 0] += 1
        measuredCounts[Entry(row: row, width: width, variant: variant), default: 0] += 1
        #endif
        let value = measure()
        values[row, default: [:]][key] = value
        return value
    }

    #if DEBUG
    /// The most times one (row, width, variant) was measured while it was not forgotten (tests): more
    /// than 1 means the cache did not answer a height it had.
    var mostMeasurementsOfOneKey: Int {
        counts.values.flatMap(\.values).max() ?? 0
    }

    /// One cached height's key, as tests see it.
    struct Entry: Hashable {
        let row: ReaderRow
        let width: CGFloat
        let variant: Int
    }

    /// How many times each (row, width, variant) was ever measured, forgotten or not (tests): a key
    /// whose count grows was measured again.
    private(set) var measuredCounts: [Entry: Int] = [:]
    #endif

    func removeAll() {
        values.removeAll()
        #if DEBUG
        counts.removeAll()
        #endif
    }

    /// Forgets the heights of `rows` at every width (their content changed; the next layout
    /// measures them): only those rows' entries are touched.
    func remove(_ rows: Set<ReaderRow>) {
        for row in rows {
            values[row] = nil
            #if DEBUG
            counts[row] = nil
            #endif
        }
    }
}

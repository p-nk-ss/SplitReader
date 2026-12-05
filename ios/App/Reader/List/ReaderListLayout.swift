import UIKit

/// The reader list's compositional layout, with one addition to UIKit's self-sizing: a row that
/// starts above the top edge when it is measured (it came in at the 160 pt estimate, e.g. while the
/// reader scrolls back after a far jump) moves the content offset by its change of height, so the
/// text below it stays where the reader sees it.
///
/// UIKit does this itself only some of the time: it puts its own `contentOffsetAdjustment` on the
/// context it invalidates with for some rows above the top, and leaves 0 for others — a row measured
/// while it straddles the edge, and some rows wholly above it. With 0, every row below moved by the
/// difference (160 → 42 pt: 118 pt). Every self-sizing passes
/// `shouldInvalidateLayout(forPreferredLayoutAttributes:…)`, followed by its own
/// `invalidateLayout(with:)` (compositional layout does not call
/// `invalidationContext(forPreferredLayoutAttributes:…)` for sizes found in its own pass): the
/// change is noted in the first and added in the second, only where UIKit's adjustment is 0. Never
/// during a jump or its hold (the hold puts its own target back), never past the content's top. The
/// layout follows no row of its own: each adjustment is the height change of the row being
/// measured, nothing else; `contentOffset` itself is never written here.
///
/// Measured on iOS 26.5 (plan 2B Task 3): in the app's flows compositional layout's own
/// `shouldInvalidateLayout(forPreferredLayoutAttributes:…)` answers false even when the size changed,
/// so no change is noted there and this compensation does not fire; UIKit's own adjustment did the
/// work in every case seen. A row on screen that changes height is kept in place by
/// `ReaderListController.rowsChanged`, not here: UIKit restores the offset after that update outside
/// any invalidation context.
final class ReaderListLayout: UICollectionViewCompositionalLayout {
    /// Whether a measured row's change of height may move the offset now (false while jumping or
    /// holding). Set by the owner; nil means never.
    var compensates: (() -> Bool)?
    /// How many adjustments were made (tests).
    private(set) var compensations = 0
    /// The height changes of rows measured above the top edge, not yet added to an invalidation, one
    /// per row: a row measured twice counts once, with its last change; different rows add up. Used
    /// at most once, dropped if compensation is off by then (a jump began in between), and at the
    /// end of every layout pass of the collection view.
    private var pending: [IndexPath: CGFloat] = [:]

    override func shouldInvalidateLayout(
        forPreferredLayoutAttributes preferred: UICollectionViewLayoutAttributes,
        withOriginalAttributes original: UICollectionViewLayoutAttributes
    ) -> Bool {
        let invalidates = super.shouldInvalidateLayout(
            forPreferredLayoutAttributes: preferred, withOriginalAttributes: original)
        pending[original.indexPath] = nil
        if invalidates, let list = collectionView, compensates?() == true {
            let top = list.contentOffset.y
            let delta = preferred.frame.height - original.frame.height
            if delta != 0, original.representedElementCategory == .cell, original.frame.minY < top {
                pending[original.indexPath] = delta
            }
        }
        return invalidates
    }

    override func invalidateLayout(with context: UICollectionViewLayoutInvalidationContext) {
        let delta = pending.values.reduce(0, +)
        pending.removeAll()
        // UIKit's own adjustment, when it made one, already covers the row.
        if delta != 0, compensates?() == true, context.contentOffsetAdjustment.y == 0, let list = collectionView {
            context.contentOffsetAdjustment.y = max(delta, -list.contentOffset.y)
            compensations += 1
        }
        // The adjustment is applied in this call, sometimes outside a layout pass: it is UIKit's
        // own move, not a scroll (`ReaderCollectionView.isLayingOut`).
        if let list = collectionView as? ReaderCollectionView {
            list.asLayout { super.invalidateLayout(with: context) }
        } else {
            super.invalidateLayout(with: context)
        }
    }

    /// The collection view's layout pass ended: a change noted in it and not added to an
    /// invalidation is not carried over to a later, unrelated one.
    func layoutPassEnded() {
        pending.removeAll()
    }
}

import MirrolitCore
import UIKit

/// The paragraphs on screen, for the translation engine (Android ReaderScreen.kt:302-314, reader
/// notes §3.7): the first and the last paragraph at least partly visible — a masthead, picture or
/// the end padding at an end names the nearest paragraph inward (`BookItemIndex.paragraphAtOrAfter`
/// at the top, `paragraphAtOrBefore` at the bottom). Reported `visibleRangeDelay` after the rows on
/// screen last changed, and at once after each jump has been applied (the restore jump among them).
/// Nothing is reported before the place is decided.
extension ReaderListController {
    static let visibleRangeDelay: TimeInterval = 0.12

    /// The first and last paragraph at least partly on screen; nil when no row is laid out there.
    func visibleRange() -> VisibleRange? {
        guard isViewLoaded else { return nil }
        let bounds = collectionView.bounds
        guard bounds.height > 0 else { return nil }
        let items = (collectionView.collectionViewLayout.layoutAttributesForElements(in: bounds) ?? [])
            .filter { $0.representedElementCategory == .cell && $0.frame.maxY > bounds.minY && $0.frame.minY < bounds.maxY }
            .map(\.indexPath.item)
        guard let first = items.min(), let last = items.max() else { return nil }
        let start = content.index.paragraphAtOrAfter(first), end = content.index.paragraphAtOrBefore(last)
        return VisibleRange(
            first: ReadingPosition(chapter: start.chapter, paragraph: start.paragraph, offset: 0),
            last: ReadingPosition(chapter: end.chapter, paragraph: end.paragraph, offset: 0))
    }

    /// Called with every place read (`readPlace`): a new range is reported once it has stayed
    /// `visibleRangeDelay`; right after a jump, at once.
    func visibleRangeSeen() {
        guard let range = visibleRange() else { return }
        if place.rangeDue {
            place.rangeDue = false
            // A re-jump to the place shown (a re-layout) shows the same paragraphs: nothing to say.
            if range == place.rangeReported {
                place.rangeTimer?.cancel()
                place.rangeTimer = nil
                place.rangeWaiting = nil
            } else {
                reportRange(range)
            }
            return
        }
        guard range != place.rangeWaiting else { return }
        place.rangeTimer?.cancel()
        place.rangeTimer = nil
        place.rangeWaiting = nil
        guard range != place.rangeReported else { return }
        place.rangeWaiting = range
        place.rangeTimer = clock.after(Self.visibleRangeDelay) { [weak self] in
            guard let self, let waiting = place.rangeWaiting else { return }
            reportRange(waiting)
        }
    }

    private func reportRange(_ range: VisibleRange) {
        place.rangeTimer?.cancel()
        place.rangeTimer = nil
        place.rangeWaiting = nil
        place.rangeReported = range
        onVisibleRange?(range.first, range.last)
    }
}

/// The first and last paragraph on screen.
struct VisibleRange: Equatable {
    var first: ReadingPosition
    var last: ReadingPosition
}

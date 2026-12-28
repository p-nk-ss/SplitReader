import MirrolitCore
import UIKit

/// The paragraphs on screen, for the translation engine (Android ReaderScreen.kt:302-314, reader
/// notes §3.7): the first and the last paragraph at least partly visible — a masthead, picture or
/// the end padding at an end names the nearest paragraph inward (`BookItemIndex.paragraphAtOrAfter`
/// at the top, `paragraphAtOrBefore` at the bottom). Read with every place read (`+Jump`'s
/// observation); when it is reported (`ReaderListReports.rangeDelay` after the rows on screen last
/// changed, at once after each jump) is `ReaderListReports`'s rule.
extension ReaderListController {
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
}

import MirrolitCore
import UIKit

/// A selected range of one paragraph's original (UTF-16 offsets), named by its paragraph — never by
/// a row index, which a reload (the illustrations toggle) gives to another row.
struct ListSelection: Equatable {
    var chapter, paragraph: Int
    var range: Range<Int>
}

/// The word popup's part of the list (Plan 2D Task 4): a long press on a word of a paragraph's
/// original reports that word's place (`onWordPressed`), and the list draws the selection it is
/// given (`setSelection`) — the highlight and handles on the selected row, the translation columns
/// dimmed. Colour and alpha only: nothing here changes a row's height, goes through `rowsChanged`,
/// re-configures a row or writes the content offset, so it works while a finger is on the list
/// (when every `rowsChanged` waits). Cells made or shown later read the selection in
/// `cellForItemAt` and `willDisplay`.
extension ReaderListController: UIGestureRecognizerDelegate {
    /// The translation column's alpha in every paragraph row while a selection is shown, and in the
    /// selected row's.
    static let dimmedTranslationAlpha: CGFloat = 0.2
    static let selectedRowTranslationAlpha: CGFloat = 0.25

    /// The selection drawn, nil for none.
    var selection: ListSelection? { selected }

    /// Draws `s` (nil: none) at once on the cells on screen — also while a finger is on the list —
    /// and on every cell configured or shown from now on, wherever `s`'s paragraph's row is.
    func setSelection(_ s: ListSelection?) {
        selected = s
        guard isViewLoaded else { return }
        for case let cell as ParagraphCell in collectionView.visibleCells {
            guard let path = collectionView.indexPath(for: cell) else { continue }
            applySelection(to: cell, item: path.item, always: true)
        }
    }

    /// The selection as row `item`'s cell must draw it: the highlight (set again when `always`, or
    /// when the cell shows another range) and the translation column's alpha. A row with no
    /// translation column keeps its alpha.
    func applySelection(to cell: ParagraphCell, item: Int, always: Bool) {
        let rows = content.index.rows
        guard rows.indices.contains(item), case let .paragraph(chapter, paragraph) = rows[item] else { return }
        let range = selected.flatMap { $0.chapter == chapter && $0.paragraph == paragraph ? $0.range : nil }
        if always || cell.textBlock.highlight != range {
            cell.setSelection(range, palette: appearance.theme)
        }
        guard cell.translation != nil else { return }
        let alpha: CGFloat = if selected == nil {
            1
        } else if range != nil {
            Self.selectedRowTranslationAlpha
        } else {
            Self.dimmedTranslationAlpha
        }
        cell.setTranslationAlpha(alpha)
    }

    // MARK: The long press

    /// Puts the long press on the list (from `viewDidLoad`): UIKit's default duration (0.5 s) and
    /// movement allowance. The list's one tap recognizer does not wait for it.
    func installLongPress() {
        longPressRecognizer.addTarget(self, action: #selector(longPressRecognized(_:)))
        longPressRecognizer.delegate = self
        collectionView.addGestureRecognizer(longPressRecognizer)
    }

    @objc func longPressRecognized(_ recognizer: UILongPressGestureRecognizer) {
        longPressed(recognizer.state, at: recognizer.location(in: collectionView))
    }

    /// The long press at `point` (the collection view's coordinates) reached `state`. On `.began`
    /// over a word of a paragraph's original: this touch no longer scrolls the list, a light haptic
    /// tap, `onWordPressed` with the character's paragraph and UTF-16 offset, and the press holds the
    /// row queue as a finger on the list until it ends or is cancelled, or a reload releases it first
    /// (`releaseLongPressHold`; ruling T4-a). Anywhere else, or with the word highlight off: nothing.
    func longPressed(_ state: UIGestureRecognizer.State, at point: CGPoint) {
        switch state {
        case .ended, .cancelled, .failed:
            releaseLongPressHold()
            return
        case .began:
            break
        default:
            return
        }
        guard let word = word(at: point) else { return }
        if !longPressHolds {
            longPressHolds = true
            selectionGestureBegan()
        }
        // The pan stops following this touch (a recognizer disabled and enabled again does not take
        // back a touch already down); the next touch scrolls as always.
        let pan = collectionView.panGestureRecognizer
        pan.isEnabled = false
        pan.isEnabled = true
        if let selectionHaptic {
            selectionHaptic()
        } else {
            UIImpactFeedbackGenerator(style: .light, view: collectionView).impactOccurred(at: point)
        }
        onWordPressed?(word.chapter, word.paragraph, word.offset)
    }

    /// The long press that selected a word stops holding the row queue: at its end, or at a reload
    /// (whose re-jump would otherwise see a finger on the list and end its own hold at once). Its
    /// later end then releases nothing.
    func releaseLongPressHold() {
        guard longPressHolds else { return }
        longPressHolds = false
        selectionGestureEnded()
    }

    /// The paragraph and UTF-16 offset of the original's character under `point` (the collection
    /// view's coordinates); nil off a paragraph's original text — the translation column with its
    /// note and button, a masthead, a picture, the end padding, the margins, the paragraph spacing,
    /// the divider's strip — on a character that selects no word (`SelectionText.word` in the
    /// paragraph's `pressLanguage`, the model's own rule: a lone dash, "…", "*", in Chinese or
    /// Japanese a punctuation mark), or with the word highlight off.
    func word(at point: CGPoint) -> (chapter: Int, paragraph: Int, offset: Int)? {
        guard wordHighlightEnabled, isViewLoaded else { return nil }
        // A second defence: the strip lies between the columns' gaps, but a glyph's box may reach past
        // its column's edge and a column held at its minimum width overlaps the strip.
        if let divider, divider.receives(at: divider.convert(point, from: collectionView)) { return nil }
        let rows = content.index.rows
        guard let path = collectionView.indexPathForItem(at: point), rows.indices.contains(path.item),
              case let .paragraph(chapter, paragraph) = rows[path.item],
              let cell = collectionView.cellForItem(at: path) as? ParagraphCell,
              let offset = cell.originalIndex(at: cell.convert(point, from: collectionView)),
              SelectionText.word(
                  in: cell.textBlock.text, at: offset,
                  language: SelectionText.pressLanguage(note: translation.note(chapter, paragraph), bookCode: sourceLanguage),
                  tokenizer: wordTokenizer) != nil else { return nil }
        return (chapter, paragraph, offset)
    }

    /// The long press begins only over a word: anywhere else it fails at once, and the touch is the
    /// tap's and the scroll's exactly as without it. The handles' drag begins only on a handle. (The
    /// controller is the delegate of these two recognizers only. Matched by class here, not by
    /// identity as in `receives`, so a test can ask with a stand-in that reports a location of its
    /// own.)
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        let point = gestureRecognizer.location(in: collectionView)
        if gestureRecognizer is HandleDragRecognizer { return handleReceives(at: point) }
        guard gestureRecognizer is UILongPressGestureRecognizer else { return true }
        return word(at: point) != nil
    }

    /// The handles' drag receives a touch only on a handle; the long press never does (the handle
    /// claims it, as on Android, so a still press on a handle selects no word).
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        receives(gestureRecognizer, at: touch.location(in: collectionView))
    }

    /// `shouldReceive` for a touch at `point` (the collection view's coordinates).
    func receives(_ gestureRecognizer: UIGestureRecognizer, at point: CGPoint) -> Bool {
        if gestureRecognizer === handleRecognizer { return handleReceives(at: point) }
        if gestureRecognizer === longPressRecognizer { return !handleReceives(at: point) }
        return true
    }

    /// The list's pan waits for the handles' drag to fail (only for a touch the drag receives), as it
    /// waits for the divider's grip: a drag from a handle never scrolls.
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer
    ) -> Bool {
        gestureRecognizer === handleRecognizer && isViewLoaded && other === collectionView.panGestureRecognizer
    }

    // MARK: The handles' drag (Task 5)

    /// The handle a drag holds and what it last read.
    struct HandleDrag {
        enum Side { case start, end }
        var side: Side
        /// The paragraph whose selection the drag began on: a move that finds another paragraph
        /// selected ends the drag.
        var chapter, paragraph: Int
        /// From the finger to the point the end is read from: where the handle was caught, the end
        /// lay at its edge, at the middle of its line — the finger does not cover the letter, and a
        /// drag that has not moved changes nothing.
        var lift: CGVector
        /// The dragged end as last reported (or as the drag found it).
        var boundary: Int
        /// The caret last read: the same caret again is not snapped again.
        var caret: Int?
    }

    /// Puts the handles' drag on the list (from `viewDidLoad`).
    func installHandleDrag() {
        handleRecognizer.addTarget(self, action: #selector(handleRecognized(_:)))
        handleRecognizer.delegate = self
        handleRecognizer.maximumNumberOfTouches = 1
        collectionView.addGestureRecognizer(handleRecognizer)
    }

    @objc func handleRecognized(_ recognizer: UIPanGestureRecognizer) {
        handleDragged(recognizer.state, at: recognizer.location(in: collectionView))
    }

    /// Whether a touch at `point` (the collection view's coordinates) catches a handle: a selection
    /// is shown on a cell on screen and `point` is within `SelectionHandlesView.hitRadius` of one of
    /// its dots — not on the divider's strip, which keeps its own drag.
    func handleReceives(at point: CGPoint) -> Bool {
        handle(at: point) != nil
    }

    /// The handle `point` catches (Kotlin: the start when no farther than the end, ReaderPane.kt:751-756)
    /// and the selected paragraph's cell.
    private func handle(at point: CGPoint) -> (side: HandleDrag.Side, cell: ParagraphCell)? {
        guard isViewLoaded, let cell = selectedCell(), let centres = cell.handleCentres() else { return nil }
        if let divider, divider.receives(at: divider.convert(point, from: collectionView)) { return nil }
        let p = cell.convert(point, from: collectionView)
        let toStart = hypot(p.x - centres.start.x, p.y - centres.start.y)
        let toEnd = hypot(p.x - centres.end.x, p.y - centres.end.y)
        let r = SelectionHandlesView.hitRadius
        if toStart < r, toStart <= toEnd { return (.start, cell) }
        if toEnd < r { return (.end, cell) }
        return nil
    }

    /// The selected paragraph's cell, when the list shows one for it and it draws the selection.
    private func selectedCell() -> ParagraphCell? {
        guard let s = selected else { return nil }
        let index = content.index
        let item = index.itemIndexOf(chapter: s.chapter, paragraph: s.paragraph)
        guard index.rows.indices.contains(item),
              index.rows[item] == .paragraph(chapter: s.chapter, paragraph: s.paragraph),
              let cell = collectionView.cellForItem(at: IndexPath(item: item, section: 0)) as? ParagraphCell,
              cell.textBlock.highlight == s.range else { return nil }
        return cell
    }

    /// The handles' drag at `point` (the collection view's coordinates) reached `state` (ruling P4's
    /// seam). `.began` on a handle starts a drag, which holds the row queue as a finger on the list
    /// (ruling T4-a). Each move reads the caret nearest the lifted point in the selected paragraph,
    /// snaps it to a word boundary (`SelectionText`), keeps at least one whole character against
    /// the other end — read from `selection`, which only its owner changes — and reports the range
    /// through `onSelectionDrag` only when the dragged end changed. `.ended`, `.cancelled` or
    /// `.failed` after a begin release the hold and call `onSelectionDragEnd` once. A move that finds
    /// another paragraph selected than the one the drag began on ends the drag as cancelled.
    func handleDragged(_ state: UIGestureRecognizer.State, at point: CGPoint) {
        switch state {
        case .began:
            guard handleDrag == nil, let caught = handle(at: point), let sel = selected,
                  let carets = caught.cell.selectionCarets() else { return }
            let from = caught.cell.convert(caught.side == .start ? carets.start : carets.end, to: collectionView)
            handleDrag = HandleDrag(
                side: caught.side, chapter: sel.chapter, paragraph: sel.paragraph,
                lift: CGVector(dx: from.x - point.x, dy: from.y - point.y),
                boundary: caught.side == .start ? sel.range.lowerBound : sel.range.upperBound)
            selectionGestureBegan()
        case .changed:
            dragMoved(to: point)
        case .ended, .cancelled, .failed:
            endHandleDrag()
        default:
            break
        }
    }

    private func dragMoved(to point: CGPoint) {
        guard var drag = handleDrag, let sel = selected else { return }
        // Another selection appeared under the drag (a second finger's long press): this drag's
        // side, lift and boundary are the old one's, so it ends rather than move the new range.
        guard sel.chapter == drag.chapter, sel.paragraph == drag.paragraph else {
            cancelHandleDrag()
            return
        }
        guard let cell = selectedCell() else { return }
        let lifted = CGPoint(x: point.x + drag.lift.dx, y: point.y + drag.lift.dy)
        guard let caret = cell.originalCaret(nearest: cell.convert(lifted, from: collectionView)),
              caret != drag.caret else { return }
        drag.caret = caret
        handleDrag = drag
        let text = cell.textBlock.text
        let length = text.utf16.count
        let boundary: Int
        switch drag.side {
        case .start:
            let snapped = SelectionText.snapToWordStart(text, caret)
            boundary = min(max(snapped, 0), SelectionText.characterBoundary(before: sel.range.upperBound, in: text))
        case .end:
            let snapped = SelectionText.snapToWordEnd(text, caret)
            boundary = max(min(snapped, length), SelectionText.characterBoundary(after: sel.range.lowerBound, in: text))
        }
        guard boundary != drag.boundary else { return }
        drag.boundary = boundary
        // Stored before the owner hears of it: a callback that ends the drag is not undone after.
        handleDrag = drag
        switch drag.side {
        case .start: onSelectionDrag?(boundary, sel.range.upperBound)
        case .end: onSelectionDrag?(sel.range.lowerBound, boundary)
        }
    }

    private func endHandleDrag() {
        guard handleDrag != nil else { return }
        handleDrag = nil
        selectionGestureEnded()
        onSelectionDragEnd?()
    }

    /// Ends a handle drag under way as cancelled (a reload re-lays the rows it reads): the hold is
    /// released, `onSelectionDragEnd` is called, and the recognizer's later moves and release arrive
    /// as `.cancelled` with nothing left to end.
    func cancelHandleDrag() {
        guard handleDrag != nil else { return }
        endHandleDrag()
        handleRecognizer.isEnabled = false
        handleRecognizer.isEnabled = true
    }

    /// Another book (`forgetPlace`, which resets the hold count): the selection gestures under way
    /// are forgotten without a report — the selection is the old book's — so their ends release
    /// nothing.
    func forgetSelectionGestures() {
        longPressHolds = false
        guard handleDrag != nil else { return }
        handleDrag = nil
        handleRecognizer.isEnabled = false
        handleRecognizer.isEnabled = true
    }
}

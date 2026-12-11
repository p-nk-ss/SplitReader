import MirrolitCore
import UIKit

/// The time source of the reader list: the hold's deadline and the position reports' debounce. The
/// app uses `SystemReaderListClock`; tests drive a manual one.
@MainActor
protocol ReaderListClock: AnyObject {
    /// Seconds on a monotonic clock.
    var now: TimeInterval { get }
    /// Calls `action` once, `seconds` from now, unless the returned timer is cancelled first.
    func after(_ seconds: TimeInterval, _ action: @escaping @MainActor () -> Void) -> any ReaderListTimer
}

@MainActor
protocol ReaderListTimer: AnyObject {
    func cancel()
}

/// The system's continuous clock and main-actor tasks: `now` and the timers' sleep read the same
/// clock, so a timer never fires before `now` has reached its time.
@MainActor
final class SystemReaderListClock: ReaderListClock {
    private let origin = ContinuousClock.now

    var now: TimeInterval {
        let elapsed = ContinuousClock.now - origin
        return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
    }

    func after(_ seconds: TimeInterval, _ action: @escaping @MainActor () -> Void) -> any ReaderListTimer {
        TaskTimer(seconds, action)
    }

    private final class TaskTimer: ReaderListTimer {
        private var task: Task<Void, Never>?

        init(_ seconds: TimeInterval, _ action: @escaping @MainActor () -> Void) {
            task = Task { @MainActor in
                try? await Task.sleep(for: .seconds(seconds))
                guard !Task.isCancelled else { return }
                action()
            }
        }

        func cancel() {
            task?.cancel()
            task = nil
        }

        isolated deinit {
            task?.cancel()
        }
    }
}

/// Where the reader list is: whether its place was decided, the running hold, the reports waiting
/// and sent, the end-of-book state. Stored by the controller; only `+Jump` reads or writes it.
struct ReaderListPlace {
    /// A jump's hold: the row and offset it keeps at the top, until `deadline`.
    struct Hold {
        let jump: ReaderJump
        let item: Int
        let offset: Int
        let deadline: TimeInterval
    }

    /// `jump` or `startAtTop` was called: reports may begin.
    var placed = false
    /// A jump asked for before the list had a size; performed at its first layout.
    var deferredJump: ReaderJump?
    var hold: Hold?
    var holdTimer: (any ReaderListTimer)?
    /// Inside `jump`'s synchronous passes: no hold pass, no report, no end-of-book check.
    var jumping = false
    /// The hold is setting the offset: the scroll callback it causes reads nothing.
    var applying = false
    /// Hold corrections in this turn of the main run loop (capped: never a layout loop).
    var corrections = 0
    var correctionsReset = false
    /// The cap stopped a correction: one more layout pass is asked for on the next turn.
    var retryScheduled = false
    /// Test hook: overrides the list's "a finger is on it" (`isTracking || isDragging`).
    var trackingOverride: Bool?
    /// Selection gestures in progress (a long press that selected a word; Task 5's handle drag): each
    /// is a finger on the list from its start to its end, whatever UIKit says of the touch it took.
    var selectionGestures = 0
    /// Test hook: overrides the list's `isDecelerating`.
    var deceleratingOverride: Bool?
    /// `rowsChanged` is re-configuring rows and keeping the row on top in place: no hold pass, no
    /// read until it is done.
    var anchoring = false
    /// Rows that changed while the list was scrolling (or inside a layout pass): re-configured when
    /// that ends.
    var queued: Set<Int> = []
    /// Checks the waiting rows again (`queueRetrySeconds`) while any waits.
    var queueRetry: (any ReaderListTimer)?
    /// How many times `setOffset` wrote the offset (tests).
    var offsetWrites = 0
    /// The position read on the last pass at the laid-out size: the place a size change keeps.
    var lastSeen: ReadingPosition?
    /// The chapter whose masthead was the row on top on that pass; nil for any other row. The
    /// place a size change keeps is then that masthead, not the paragraph below it that `lastSeen` names.
    var lastSeenMasthead: Int?
    /// A changed position not yet reported, and the last one reported.
    var waiting: ReadingPosition?
    var reported: ReadingPosition?
    var reportTimer: (any ReaderListTimer)?
    var bookEnd: BookEnd = .notAtEnd
    /// The visible range (`+VisibleRange`): waiting for its delay, last reported, and whether the
    /// next one read is reported at once (a jump was just applied).
    var rangeWaiting: VisibleRange?
    var rangeReported: VisibleRange?
    var rangeTimer: (any ReaderListTimer)?
    var rangeDue = false
    /// Synchronous layout + set-offset passes a jump makes (tests lower it to leave the rest to the hold).
    var jumpPasses = ReaderListController.jumpPasses
}

/// The list's sense of place (FINDINGS "Holding the place" 1–4, 6; Android `ScrollHold.kt`,
/// ReaderScreen.kt:257-296). `jump` is the only way the app moves the list to a place: it puts the
/// target at the top in at most `jumpPasses` synchronous passes, then for `holdSeconds` every layout
/// pass re-applies it while rows settle. A user drag, the deadline, another jump or a scroll the app
/// did not make (outside UIKit's layout pass: VoiceOver, keyboard, pointer wheel) ends the hold —
/// not UIKit's own offset moves inside its layout pass while cells size themselves
/// (`ReaderCollectionView.isLayingOut`). A jump that arrives while a finger is on the list moves it
/// once and does not hold. `setOffset` is the one writer of the offset: the jump, its hold, and
/// `rowsChanged` putting the row on top back after a re-configure at rest; nothing else sets it. The position at the top is reported 300 ms after it last changed;
/// the end of the book is a state with an anchor (`bookEndAfter`), not the viewport.
extension ReaderListController {
    nonisolated static let jumpPasses = 6
    static let holdSeconds: TimeInterval = 10
    static let reportDelay: TimeInterval = 0.3
    /// Off by no more than this, the list is at its target.
    static let holdTolerance: CGFloat = 0.25
    /// The most hold corrections in one turn of the run loop.
    static let correctionsPerTurn = 8

    // MARK: Jump

    /// Moves the list to `jump` — its paragraph and offset, or its chapter's masthead — and holds it
    /// there. An offset beyond the paragraph's height lands on the paragraph's last point; a
    /// paragraph the chapter lacks lands on its chapter's masthead, shown from its top.
    func jump(_ jump: ReaderJump) {
        guard isViewLoaded, laidOutSize != .zero else {
            place.deferredJump = jump
            place.placed = true
            return
        }
        place.deferredJump = nil
        place.placed = true
        place.holdTimer?.cancel()
        let rows = content.index.rows.count
        let target = content.index.scrollTargetOf(jump)
        let item = min(max(0, target.item), rows - 1)
        // The offset belongs to the paragraph: on any other row (a missing paragraph's masthead) it is 0.
        let isParagraph = if case .paragraph = content.index.rows[item] { true } else { false }
        place.hold = ReaderListPlace.Hold(
            jump: jump, item: item, offset: isParagraph ? max(0, target.offset) : 0,
            deadline: clock.now + Self.holdSeconds)
        place.jumping = true
        // A fling still running would move the list on from the target, outside any layout pass —
        // a scroll that ends the hold: setting the offset where it is stops it first.
        if decelerating { setOffset(collectionView.contentOffset.y) }
        // Rows that changed during a scroll: the jump places the list after them.
        if !place.queued.isEmpty {
            let queued = place.queued
            place.queued = []
            place.queueRetry?.cancel()
            place.queueRetry = nil
            reconfigure(queued)
        }
        // A far jump lands on estimated heights; the rows there size themselves on the first pass,
        // which moves the target. A few synchronous passes settle what is on screen now.
        for _ in 0..<place.jumpPasses {
            collectionView.layoutIfNeeded()
            guard let y = holdY(), abs(collectionView.contentOffset.y - y) > Self.holdTolerance else { break }
            setOffset(y)
        }
        place.jumping = false
        if fingerOnList {
            endHold()  // the reader is scrolling: the jump is applied once, the place is theirs
        } else {
            armHoldTimer(Self.holdSeconds)
        }
        place.rangeDue = true  // the engine hears of the new place at once
        readPlace()
    }

    private func armHoldTimer(_ seconds: TimeInterval) {
        place.holdTimer?.cancel()
        place.holdTimer = clock.after(seconds) { [weak self] in self?.holdExpired() }
    }

    /// A finger is on the list (touching or dragging it, or holding a selection gesture).
    private var fingerOnList: Bool {
        place.selectionGestures > 0
            || (place.trackingOverride ?? (collectionView.isTracking || collectionView.isDragging))
    }

    /// A selection gesture began (ruling T4-a): until `selectionGestureEnded`, the list counts a finger
    /// on it — rows queue and no offset is written — even though the gesture took the touch from the
    /// list (a recognised long press cancels it). Each call is paired with one `selectionGestureEnded`.
    func selectionGestureBegan() {
        place.selectionGestures += 1
    }

    /// A selection gesture ended or was cancelled: rows that waited for it are re-configured as at a
    /// touch's end (next turn, once no finger is on the list; the retry stays armed meanwhile).
    func selectionGestureEnded() {
        guard place.selectionGestures > 0 else { return }
        place.selectionGestures -= 1
        touchesEnded()
    }

    /// Another book: nothing of the old book's place (hold, reports, end state) carries over; the
    /// owner decides the new place with `jump` or `startAtTop`.
    func forgetPlace() {
        place.holdTimer?.cancel()
        place.reportTimer?.cancel()
        place.queueRetry?.cancel()
        place.rangeTimer?.cancel()
        place = ReaderListPlace(jumpPasses: place.jumpPasses)
        // The count of selection gestures starts again at 0: a gesture held across the change must not
        // release a later gesture's hold when it ends (`+Selection`).
        forgetSelectionGestures()
    }

    /// Starts the list at the top of the book (the saved place is the book's start): reports begin.
    /// Safe before the view exists: the first layout pass reads the place. A list that is not at its
    /// top (it showed another book) goes there through `jump`, to the first masthead.
    func startAtTop() {
        if isViewLoaded, laidOutSize != .zero, collectionView.contentOffset.y != 0 {
            jump(ReaderJump(position: .START, atChapterStart: true))
            return
        }
        place.placed = true
        place.rangeDue = true
        readPlace()
    }

    /// A jump's hold is running.
    var isHolding: Bool {
        guard let hold = place.hold else { return false }
        return clock.now <= hold.deadline
    }

    func performDeferredJump() {
        if let jump = place.deferredJump { self.jump(jump) }
    }

    /// The place to keep across a reload or a size change: the running jump, or the place seen at
    /// the top on the last pass at the laid-out size — a chapter's masthead (shown from its top, even
    /// when it was partly scrolled past) or the position. nil before the place was decided.
    func placeBeforeChange() -> ReaderJump? {
        guard place.placed else { return nil }
        if let jump = place.deferredJump { return jump }
        if isHolding, let hold = place.hold { return hold.jump }
        let seen: (position: ReadingPosition, masthead: Int?)
        if let position = place.lastSeen {
            seen = (position, place.lastSeenMasthead)
        } else if let top = readableTop() {
            seen = top
        } else {
            return nil
        }
        if let chapter = seen.masthead {
            return ReaderJump(position: ReadingPosition(chapter: chapter, paragraph: 0, offset: 0), atChapterStart: true)
        }
        return ReaderJump(position: seen.position)
    }

    /// The offset into a row the hold keeps: never past the row's last point.
    private func clampedOffset(in row: CGRect) -> Int {
        guard let hold = place.hold else { return 0 }
        return min(hold.offset, Self.lastPoint(of: row))
    }

    /// The largest whole-point offset into a row that still shows some of it (ruling R2): one rule
    /// for the hold and for the anchor at rest, so a fractional height gives both the same place.
    static func lastPoint(of row: CGRect) -> Int {
        max(0, Int(row.height) - 1)
    }

    /// The offset into its row the running hold keeps (clamped to the row as it is now); nil without
    /// a hold or a laid-out target row (test hook).
    var heldOffset: Int? {
        guard let hold = place.hold, let row = frame(of: hold.item) else { return nil }
        return clampedOffset(in: row)
    }

    /// The content offset that puts the hold's target at the top, clamped to the scrollable range.
    private func holdY() -> CGFloat? {
        guard let hold = place.hold, let row = frame(of: hold.item) else { return nil }
        let maxY = max(0, collectionView.contentSize.height - collectionView.bounds.height)
        return min(max(0, row.minY + CGFloat(clampedOffset(in: row))), maxY)
    }

    /// The hold's target cannot reach the top (its place lies beyond the largest offset: a last
    /// chapter shorter than the screen) and the list has settled at that largest offset. The paragraph
    /// on top is then the real one, not the target: it is what is read and reported, while the hold
    /// keeps the list there. While the list is still off the hold's offset, the target is reported.
    private func holdSettledShort() -> Bool {
        guard let hold = place.hold, let row = frame(of: hold.item), let y = holdY() else { return false }
        let wanted = row.minY + CGFloat(clampedOffset(in: row))
        return wanted - y > Self.holdTolerance && abs(collectionView.contentOffset.y - y) <= Self.holdTolerance
    }

    private func setOffset(_ y: CGFloat) {
        place.applying = true
        collectionView.setContentOffset(CGPoint(x: collectionView.contentOffset.x, y: y), animated: false)
        place.applying = false
        place.offsetWrites += 1
    }

    private func holdExpired() {
        guard let hold = place.hold else { return }
        let left = hold.deadline - clock.now
        guard left <= 0 else {
            armHoldTimer(left)  // woke early: wait for the rest
            return
        }
        endHold()
        readPlace()
    }

    private func endHold() {
        place.hold = nil
        place.holdTimer?.cancel()
        place.holdTimer = nil
    }

    /// Called after every layout pass of the list (its `didLayout`): a running hold re-applies its
    /// target when the list is off by more than the tolerance, then the place is read. Never reloads
    /// or invalidates anything; at most `correctionsPerTurn` corrections in one run-loop turn.
    func listDidLayout() {
        guard !place.jumping, !place.applying, !place.anchoring else { return }
        if place.hold != nil, !isHolding { endHold() }
        if isHolding, !collectionView.isDragging, !decelerating,
           let y = holdY(), abs(collectionView.contentOffset.y - y) > Self.holdTolerance {
            if place.corrections < Self.correctionsPerTurn {
                place.corrections += 1
                if !place.correctionsReset {
                    place.correctionsReset = true
                    RunLoop.main.perform { [weak self] in
                        MainActor.assumeIsolated {
                            self?.place.corrections = 0
                            self?.place.correctionsReset = false
                        }
                    }
                }
                setOffset(y)  // marks the list for another pass in this cycle; its `didLayout` reads the place
                return
            }
            // Capped in this turn: one more pass on the next turn, so the hold is not left off target.
            if !place.retryScheduled {
                place.retryScheduled = true
                RunLoop.main.perform { [weak self] in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.place.retryScheduled = false
                        self.place.corrections = 0
                        self.place.correctionsReset = false
                        self.collectionView.setNeedsLayout()
                    }
                }
            }
        }
        readPlace()
    }

    // MARK: Rows that change height

    /// The most corrections one re-configure makes (the second only when the first itself changed
    /// the layout).
    static let anchorPasses = 2
    /// While rows wait (a finger rests on the list, a scroll runs), how often the wait is checked
    /// again — the net for an end of touch or scroll that sends no callback.
    static let queueRetrySeconds: TimeInterval = 0.25

    /// The rows at `items` show something new, perhaps of another height (a translation arrived).
    /// The only way a row on screen changes: its cached height is dropped and its cell configured
    /// again (`reconfigureItems`, which UIKit always sizes), laid out in the same turn, before
    /// anything is drawn:
    /// - at rest, the row on top is put back where it was on screen through `setOffset` (UIKit,
    ///   after that update, keeps the first row at least half on screen still and so moves a row on
    ///   top less than half visible by its whole change — measured 55 pt), its offset clamped to its
    ///   new height minus 1 pt when it shrank past it (ruling R2) and to the content's range; no hold
    ///   starts and the reported position is unchanged (but for that clamp);
    /// - during a hold, the hold's target is put back the same way and the hold runs on;
    /// - while a finger is on the list or it decelerates, nothing is re-configured and no offset is
    ///   written: the rows wait for the scroll's end, a touch's end, a jump or the retry
    ///   (`queueRetrySeconds`); a cell made meanwhile is configured from the current data;
    /// - called inside a layout pass or while rows are being re-configured, the rows wait for the
    ///   next turn.
    /// A row without a cell is measured when it next appears.
    func rowsChanged(_ items: [Int]) {
        let rows = content.index.rows
        let valid = Set(items.filter { $0 >= 0 && $0 < rows.count })
        guard !valid.isEmpty else { return }
        heights.remove(Set(valid.map { rows[$0] }))
        guard isViewLoaded, laidOutSize != .zero else { return }
        if place.anchoring || place.jumping || collectionView.isLayingOut {
            place.queued.formUnion(valid)
            RunLoop.main.perform { [weak self] in
                MainActor.assumeIsolated { self?.flushQueuedRows() }
            }
        } else if scrolling {
            place.queued.formUnion(valid)
            armQueueRetry()
        } else {
            reconfigureInPlace(valid)
        }
    }

    /// Re-configures the rows that waited. From a scroll's end callback the scroll is over whatever
    /// the flags still say; otherwise only when no finger is on the list and it does not decelerate.
    /// Whenever it returns with rows still waiting (it could not run, or rows changed while it ran),
    /// the retry is armed: no row waits without a way out.
    func flushQueuedRows(scrollEnded: Bool = false) {
        defer { if !place.queued.isEmpty { armQueueRetry() } }
        guard !place.queued.isEmpty, isViewLoaded, !place.anchoring, !place.jumping,
              !collectionView.isLayingOut, scrollEnded || !scrolling else { return }
        let queued = place.queued
        place.queued = []
        place.queueRetry?.cancel()
        place.queueRetry = nil
        reconfigureInPlace(queued)
    }

    /// A touch on the list ended or was cancelled: rows that waited for it are re-configured on the
    /// next turn, once no finger is on the list (a resting finger sends no scroll callback).
    func touchesEnded() {
        guard !place.queued.isEmpty else { return }
        RunLoop.main.perform { [weak self] in
            MainActor.assumeIsolated { self?.flushQueuedRows() }
        }
    }

    /// Rows a re-configure from now on must not touch (`recolourRows`): those still waiting.
    var waitingRows: Set<Int> { place.queued }

    /// Forgets the waiting rows (the rows changed: their indices name other rows; a reload
    /// configures every cell from the current data), and the heights their cells cached for their
    /// old content while they waited. Called while `content` still has the old rows.
    func dropWaitingRows() {
        let rows = content.index.rows
        heights.remove(Set(place.queued.filter { rows.indices.contains($0) }.map { rows[$0] }))
        place.queued = []
        place.queueRetry?.cancel()
        place.queueRetry = nil
    }

    /// Checks the waiting rows again every `queueRetrySeconds` until none waits.
    private func armQueueRetry() {
        guard place.queueRetry == nil else { return }
        place.queueRetry = clock.after(Self.queueRetrySeconds) { [weak self] in
            guard let self else { return }
            place.queueRetry = nil
            flushQueuedRows()
            if !place.queued.isEmpty { armQueueRetry() }
        }
    }

    /// A finger is on the list or it decelerates.
    private var scrolling: Bool { fingerOnList || decelerating }

    private var decelerating: Bool {
        place.deceleratingOverride ?? collectionView.isDecelerating
    }

    /// Configures again the cells the list has for `items` (a cell UIKit keeps for a row off screen
    /// too: it may be shown again without being asked for). Their cached heights are dropped again
    /// first: a cell on screen measured while it waited cached its old content's height.
    private func reconfigure(_ items: Set<Int>) {
        let rows = content.index.rows
        let valid = items.filter { $0 < rows.count }
        heights.remove(Set(valid.map { rows[$0] }))
        let paths = valid.sorted().map { IndexPath(item: $0, section: 0) }
            .filter { collectionView.cellForItem(at: $0) != nil }
        guard !paths.isEmpty else { return }
        UIView.performWithoutAnimation {
            collectionView.reconfigureItems(at: paths)
        }
    }

    /// `reconfigure`, laid out at once, then the place put back in the same turn: during a hold its
    /// target, otherwise the row that was on top, where it was on screen — its offset into the row
    /// clamped to the row's new height minus 1 pt (ruling R2) and to the content's range.
    private func reconfigureInPlace(_ items: Set<Int>) {
        let anchor = topRow().flatMap { top in
            frame(of: top.item).map { (item: top.item, into: collectionView.contentOffset.y - $0.minY) }
        }
        place.anchoring = true
        reconfigure(items)
        collectionView.layoutIfNeeded()
        for _ in 0..<Self.anchorPasses {
            let wanted: CGFloat
            if isHolding {
                guard let y = holdY() else { break }
                wanted = y
            } else {
                guard let anchor, let row = frame(of: anchor.item) else { break }
                let maxY = max(0, collectionView.contentSize.height - collectionView.bounds.height)
                wanted = min(row.minY + min(max(0, anchor.into), CGFloat(Self.lastPoint(of: row))), maxY)
            }
            guard abs(collectionView.contentOffset.y - wanted) > Self.holdTolerance else { break }
            setOffset(wanted)
            collectionView.layoutIfNeeded()
        }
        place.anchoring = false
        readPlace()
    }

    // MARK: Scrolling

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate { flushQueuedRows(scrollEnded: true) }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        flushQueuedRows(scrollEnded: true)
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        flushQueuedRows(scrollEnded: true)
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        endHold()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        // Inside UIKit's own layout pass the offset is UIKit's; `listDidLayout` reads the place after it.
        guard !place.jumping, !place.applying, !place.anchoring, !collectionView.isLayingOut else { return }
        // Not ours and not UIKit's layout: a finger, or a scroll the app did not make (VoiceOver,
        // keyboard, pointer wheel — plan 2B "Differs from Android" 6). It ends a hold, and the
        // place it moved to is kept and reported.
        if isHolding { endHold() }
        readPlace()
    }

    // MARK: Position

    /// The row at the top edge of the list and the points scrolled into it; nil for no rows.
    private func topRow() -> (item: Int, offset: CGFloat)? {
        let top = max(0, collectionView.contentOffset.y)
        let probe = CGRect(x: 0, y: top, width: max(1, collectionView.bounds.width), height: 1)
        let found = (collectionView.collectionViewLayout.layoutAttributesForElements(in: probe) ?? [])
            .filter { $0.representedElementCategory == .cell && $0.frame.maxY > top }
            .min { $0.indexPath.item < $1.indexPath.item }
        guard let found else { return nil }
        return (found.indexPath.item, top - found.frame.minY)
    }

    /// The Reading position at the top edge of the list (`BookItemIndex.positionAt`); while a hold
    /// runs, the hold's target (its offset clamped to the target row as it is now) — unless the target
    /// cannot reach the top and the list has settled at the end (`holdSettledShort`). When no row is
    /// laid out at the top: the last position read, else the book's start (never reported).
    func currentPosition() -> ReadingPosition {
        readablePosition() ?? place.lastSeen ?? .START
    }

    /// The position at the top, or nil when no row is laid out there (nothing to read or report).
    private func readablePosition() -> ReadingPosition? {
        readableTop()?.position
    }

    /// `readablePosition`, with the chapter whose masthead is the row it was read from (nil for a
    /// paragraph, picture or the end padding).
    private func readableTop() -> (position: ReadingPosition, masthead: Int?)? {
        guard isViewLoaded else { return nil }
        let item: Int, offset: Int
        if isHolding, let hold = place.hold, !holdSettledShort() {
            item = hold.item
            offset = frame(of: hold.item).map { clampedOffset(in: $0) } ?? 0
        } else if let top = topRow() {
            item = top.item
            offset = Int(top.offset.rounded())
        } else {
            return nil
        }
        let masthead: Int? = if case let .masthead(chapter) = content.index.rows[item] { chapter } else { nil }
        return (content.index.positionAt(itemIndex: item, itemOffset: offset), masthead)
    }

    /// Reads the position and the end of the book after a layout pass or a scroll, at the laid-out
    /// size only (a pass at a new size comes before the controller re-jumps to the place).
    private func readPlace() {
        guard place.placed, isViewLoaded, !place.jumping, place.deferredJump == nil,
              collectionView.bounds.size == laidOutSize, laidOutSize != .zero,
              let top = readableTop() else { return }
        place.lastSeen = top.position
        place.lastSeenMasthead = top.masthead
        positionSeen(top.position)
        visibleRangeSeen()
        // While the hold is still correcting, the list is not where it is going: no end state yet.
        if isHolding, let y = holdY(), abs(collectionView.contentOffset.y - y) > Self.holdTolerance { return }
        checkBookEnd()
    }

    /// Debounce + distinct: a position different from the last reported is sent 300 ms after the
    /// top last changed.
    private func positionSeen(_ position: ReadingPosition) {
        if position == place.reported {
            place.waiting = nil
            place.reportTimer?.cancel()
            place.reportTimer = nil
            return
        }
        guard position != place.waiting else { return }
        place.waiting = position
        place.reportTimer?.cancel()
        place.reportTimer = clock.after(Self.reportDelay) { [weak self] in self?.report() }
    }

    private func report() {
        place.reportTimer?.cancel()
        place.reportTimer = nil
        guard let position = place.waiting else { return }
        place.waiting = nil
        place.reported = position
        onPositionChanged?(position)
    }

    /// Reports a waiting change now (the reader is leaving); does nothing when none waits.
    func flushPosition() {
        readPlace()
        report()
    }

    // MARK: End of book

    /// `bookEndAfter` on the list as it is; `onBookEndChanged` on entering or leaving the state.
    private func checkBookEnd() {
        let total = content.index.rows.count
        let top = collectionView.contentOffset.y
        let last = IndexPath(item: total - 2, section: 0)
        var lastRowBottom: Double?
        if total >= 2, collectionView.indexPathsForVisibleItems.contains(last), let row = frame(of: last.item) {
            lastRowBottom = Double(row.maxY - top)
        }
        let first = topRow()
        let view = BookEndView(
            lastRowBottom: lastRowBottom, totalItems: total, viewportEnd: Double(collectionView.bounds.height),
            // Not a bottom bounce of a list that cannot scroll.
            scrolledDown: top > 0 && collectionView.contentSize.height > collectionView.bounds.height,
            firstIndex: first?.item ?? 0, firstOffset: Int((first?.offset ?? 0).rounded()))
        let wasAtEnd = place.bookEnd != .notAtEnd
        place.bookEnd = bookEndAfter(place.bookEnd, view)
        let atEnd = place.bookEnd != .notAtEnd
        if atEnd != wasAtEnd { onBookEndChanged?(atEnd) }
    }

    /// The end-of-book state (test hook).
    var isAtBookEnd: Bool { place.bookEnd != .notAtEnd }
}

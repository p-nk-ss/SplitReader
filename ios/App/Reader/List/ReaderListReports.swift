import Foundation
import MirrolitCore

/// The first and last paragraph on screen.
struct VisibleRange: Equatable {
    var first: ReadingPosition
    var last: ReadingPosition
}

/// What the reader list saw after a layout pass or a scroll, at its laid-out size, with its place
/// decided and no jump under way (the list decides whether an observation exists at all; the
/// reports never second-guess it).
struct ReaderListObservation: Equatable {
    /// The Reading position on top: the hold's target while a hold runs, unless the target cannot
    /// reach the top and the list settled at its end (`ReaderListController.readableTop`).
    var position: ReadingPosition
    /// The first and last paragraph at least partly on screen; nil when no row is laid out there.
    var range: VisibleRange?
    /// The list as the end-of-book rule reads it; nil while a hold is still off its target (the
    /// list is not where it is going: the end state is left as it is).
    var bookEnd: BookEndView?
}

/// The reader list's reports, as values (spec 2026-12-27, candidate 6): fed observations by the
/// list, it decides what reaches the owner and when, on the list's clock. No UIKit: tested with a
/// manual clock and no window (`ReaderListReportsTests`).
///
/// - **Position:** a position different from the last reported is sent `positionDelay` after the
///   top last changed to a new value; the same waiting value again does not restart the wait; a
///   return to the reported value drops the waiting one.
/// - **Visible range:** a new range is sent once it has stayed `rangeDelay`; the same waiting range
///   does nothing; a return to the reported one drops the waiting one. After `jumped()`, the next
///   observation that has a range sends it at once — unless it equals the last reported (a re-jump
///   to the place shown), which drops any waiting one instead.
/// - **End of book:** Core's `bookEndAfter` on each observation's view; `onBookEnd` on entering or
///   leaving the state only.
/// - **Flush** (spec D1): the observation made now, if the list could make one, is fed as any
///   other, then the waiting position (if any) is sent at once. Never a value equal to the last
///   reported; the range and the end of book are not flushed.
/// - **Reset** (another book): both waits cancelled, nothing of the old book's reports kept; a book
///   end that was on is reported off (spec D3a).
@MainActor
final class ReaderListReports {
    static let positionDelay: TimeInterval = 0.3
    static let rangeDelay: TimeInterval = 0.12

    var onPosition: ((ReadingPosition) -> Void)?
    var onRange: ((VisibleRange) -> Void)?
    var onBookEnd: ((Bool) -> Void)?

    private let clock: any ReaderListClock
    private var waiting: ReadingPosition?
    private var reported: ReadingPosition?
    private var positionTimer: (any ReaderListTimer)?
    private var rangeWaiting: VisibleRange?
    private var rangeReported: VisibleRange?
    private var rangeTimer: (any ReaderListTimer)?
    /// A jump was just applied: the next range observed is reported at once.
    private var rangeDue = false
    private var bookEnd: BookEnd = .notAtEnd

    init(clock: any ReaderListClock) {
        self.clock = clock
    }

    /// The end-of-book state.
    var isAtBookEnd: Bool { bookEnd != .notAtEnd }

    /// A jump (or the start at the top) was just applied: the engine hears of the new place at once.
    func jumped() {
        rangeDue = true
    }

    /// One observation: position, then range, then the end of the book.
    func observe(_ observation: ReaderListObservation) {
        positionSeen(observation.position)
        if let range = observation.range { rangeSeen(range) }
        if let view = observation.bookEnd { bookEndSeen(view) }
    }

    /// The reader is leaving (spec D1): `observation` is what the list sees now, nil when it cannot
    /// observe (jumping, a deferred jump, a new size, not placed).
    func flush(_ observation: ReaderListObservation?) {
        if let observation { observe(observation) }
        reportPosition()
    }

    /// Another book.
    func reset() {
        positionTimer?.cancel()
        positionTimer = nil
        rangeTimer?.cancel()
        rangeTimer = nil
        waiting = nil
        reported = nil
        rangeWaiting = nil
        rangeReported = nil
        rangeDue = false
        let wasAtEnd = isAtBookEnd
        bookEnd = .notAtEnd
        if wasAtEnd { onBookEnd?(false) }
    }

    // MARK: Position

    private func positionSeen(_ position: ReadingPosition) {
        if position == reported {
            waiting = nil
            positionTimer?.cancel()
            positionTimer = nil
            return
        }
        guard position != waiting else { return }
        waiting = position
        positionTimer?.cancel()
        positionTimer = clock.after(Self.positionDelay) { [weak self] in self?.reportPosition() }
    }

    private func reportPosition() {
        positionTimer?.cancel()
        positionTimer = nil
        guard let position = waiting else { return }
        waiting = nil
        reported = position
        onPosition?(position)
    }

    // MARK: Visible range

    private func rangeSeen(_ range: VisibleRange) {
        if rangeDue {
            rangeDue = false
            // A re-jump to the place shown (a re-layout) shows the same paragraphs: nothing to say.
            if range == rangeReported {
                cancelWaitingRange()
            } else {
                reportRange(range)
            }
            return
        }
        guard range != rangeWaiting else { return }
        cancelWaitingRange()
        guard range != rangeReported else { return }
        rangeWaiting = range
        rangeTimer = clock.after(Self.rangeDelay) { [weak self] in
            guard let self, let waiting = rangeWaiting else { return }
            reportRange(waiting)
        }
    }

    private func cancelWaitingRange() {
        rangeTimer?.cancel()
        rangeTimer = nil
        rangeWaiting = nil
    }

    private func reportRange(_ range: VisibleRange) {
        cancelWaitingRange()
        rangeReported = range
        onRange?(range)
    }

    // MARK: End of book

    private func bookEndSeen(_ view: BookEndView) {
        let wasAtEnd = isAtBookEnd
        bookEnd = bookEndAfter(bookEnd, view)
        if isAtBookEnd != wasAtEnd { onBookEnd?(isAtBookEnd) }
    }
}

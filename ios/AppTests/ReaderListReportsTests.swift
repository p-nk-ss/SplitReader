import MirrolitCore
import Testing
@testable import Mirrolit

/// The reader list's reporting rules as values (`ReaderListReports`): a manual clock, no window.
/// The hosted suites (`ReaderListPositionTests`, `…BookEndTests`, `…TranslationTests`) keep the
/// wiring: what the list observes and when.
@MainActor
struct ReaderListReportsTests {
    private let clock = ManualClock()
    private let reports: ReaderListReports
    private let log = Log()

    final class Log {
        var positions: [ReadingPosition] = []
        var ranges: [VisibleRange] = []
        var bookEnds: [Bool] = []
        /// The callbacks in the order they ran.
        var order: [String] = []
    }

    init() {
        reports = ReaderListReports(clock: clock)
        let log = log
        reports.onPosition = {
            log.positions.append($0)
            log.order.append("position")
        }
        reports.onRange = {
            log.ranges.append($0)
            log.order.append("range")
        }
        reports.onBookEnd = {
            log.bookEnds.append($0)
            log.order.append("bookEnd")
        }
    }

    private static func p(_ paragraph: Int, _ offset: Int = 0) -> ReadingPosition {
        ReadingPosition(chapter: 1, paragraph: paragraph, offset: offset)
    }

    private static func r(_ first: Int, _ last: Int) -> VisibleRange {
        VisibleRange(first: p(first), last: p(last))
    }

    private static let atEnd = BookEndView(
        lastRowBottom: 500, totalItems: 10, viewportEnd: 600, scrolledDown: true, firstIndex: 7, firstOffset: 20)
    private static let notAtEnd = BookEndView(
        lastRowBottom: nil, totalItems: 10, viewportEnd: 600, scrolledDown: true, firstIndex: 3, firstOffset: 0)

    private func see(_ position: ReadingPosition, range: VisibleRange? = nil, bookEnd: BookEndView? = nil) {
        reports.observe(ReaderListObservation(position: position, range: range, bookEnd: bookEnd))
    }

    private func observation(_ position: ReadingPosition) -> ReaderListObservation {
        ReaderListObservation(position: position, range: nil, bookEnd: nil)
    }

    /// `position` reported, nothing waiting.
    private func reported(_ position: ReadingPosition) {
        see(position)
        clock.advance(1)
        #expect(log.positions.last == position)
    }

    // MARK: Position

    @Test("a position is reported 0.3 s after it was seen, not before")
    func positionDelay() {
        see(Self.p(4))
        clock.advance(0.299)
        #expect(log.positions.isEmpty)
        clock.advance(0.001)
        #expect(log.positions == [Self.p(4)])
    }

    @Test("the same waiting position seen again does not restart the wait")
    func sameWaitingKeepsTimer() {
        see(Self.p(4))
        clock.advance(0.2)
        see(Self.p(4))
        clock.advance(0.1)
        #expect(log.positions == [Self.p(4)])
    }

    @Test("a new position restarts the wait and replaces the waiting one")
    func newValueRestarts() {
        see(Self.p(4))
        clock.advance(0.2)
        see(Self.p(5))
        clock.advance(0.2)
        #expect(log.positions.isEmpty)
        clock.advance(0.1)
        #expect(log.positions == [Self.p(5)])
    }

    @Test("a return to the reported position drops the waiting one: a flush then sends nothing")
    func returnToReportedCancels() {
        reported(Self.p(4))
        see(Self.p(5))
        see(Self.p(4))
        reports.flush(nil)
        clock.advance(1)
        #expect(log.positions == [Self.p(4)])
    }

    @Test("A → B → A within 0.3 s, A reported: nothing more is reported")
    func awayAndBack() {
        reported(Self.p(4))
        see(Self.p(5))
        clock.advance(0.1)
        see(Self.p(4))
        clock.advance(1)
        #expect(log.positions == [Self.p(4)])
    }

    // MARK: Visible range

    @Test("a range is reported 0.12 s after it was seen, not before")
    func rangeDelay() {
        see(Self.p(4), range: Self.r(4, 9))
        clock.advance(0.119)
        #expect(log.ranges.isEmpty)
        clock.advance(0.001)
        #expect(log.ranges == [Self.r(4, 9)])
    }

    @Test("the same waiting range seen again does nothing (the wait is not restarted)")
    func sameWaitingRange() {
        see(Self.p(4), range: Self.r(4, 9))
        clock.advance(0.1)
        see(Self.p(4), range: Self.r(4, 9))
        clock.advance(0.02)
        #expect(log.ranges == [Self.r(4, 9)])
    }

    @Test("a range equal to the reported one drops the waiting one")
    func rangeBackToReported() {
        see(Self.p(4), range: Self.r(4, 9))
        clock.advance(1)
        see(Self.p(5), range: Self.r(5, 10))
        see(Self.p(4), range: Self.r(4, 9))
        clock.advance(1)
        #expect(log.ranges == [Self.r(4, 9)])
    }

    @Test("after a jump the range is reported at once")
    func rangeAtOnceAfterJump() {
        reports.jumped()
        see(Self.p(4), range: Self.r(4, 9))
        #expect(log.ranges == [Self.r(4, 9)])
        clock.advance(1)
        #expect(log.ranges == [Self.r(4, 9)])
    }

    @Test("after a jump a range equal to the last reported is not reported again, and drops a waiting one")
    func jumpToSameRange() {
        see(Self.p(4), range: Self.r(4, 9))
        clock.advance(1)
        see(Self.p(5), range: Self.r(5, 10))
        reports.jumped()
        see(Self.p(4), range: Self.r(4, 9))
        clock.advance(1)
        #expect(log.ranges == [Self.r(4, 9)])
    }

    @Test("the jump's at-once is used by the next observation with a range; one without a range keeps it")
    func jumpConsumedOnce() {
        reports.jumped()
        see(Self.p(4))
        see(Self.p(4), range: Self.r(4, 9))
        #expect(log.ranges == [Self.r(4, 9)])
        see(Self.p(5), range: Self.r(5, 10))
        #expect(log.ranges == [Self.r(4, 9)])
        clock.advance(0.12)
        #expect(log.ranges == [Self.r(4, 9), Self.r(5, 10)])
    }

    // MARK: End of book

    @Test("the end of the book is reported on entering and leaving only")
    func bookEndOnChange() {
        see(Self.p(4), bookEnd: Self.notAtEnd)
        #expect(log.bookEnds.isEmpty)
        see(Self.p(8), bookEnd: Self.atEnd)
        see(Self.p(8), bookEnd: Self.atEnd)
        #expect(log.bookEnds == [true])
        #expect(reports.isAtBookEnd)
        var back = Self.notAtEnd
        back.firstIndex = 6
        see(Self.p(7), bookEnd: back)
        #expect(log.bookEnds == [true, false])
        #expect(!reports.isAtBookEnd)
    }

    @Test("an observation without an end-of-book view (a hold off its target) leaves the state")
    func bookEndSuppressed() {
        see(Self.p(8), bookEnd: Self.atEnd)
        see(Self.p(2))
        #expect(log.bookEnds == [true])
        #expect(reports.isAtBookEnd)
    }

    @Test("reset for another book reports the end of the book off when it was on, and nothing otherwise")
    func resetEndsBookEnd() {
        reports.reset()
        #expect(log.bookEnds.isEmpty)
        see(Self.p(8), bookEnd: Self.atEnd)
        reports.reset()
        #expect(log.bookEnds == [true, false])
        #expect(!reports.isAtBookEnd)
        reports.reset()
        #expect(log.bookEnds == [true, false])
    }

    // MARK: Flush (spec D1)

    @Test("a flush when nothing changed sends nothing")
    func flushNothingChanged() {
        reports.flush(nil)
        reported(Self.p(4))
        reports.flush(observation(Self.p(4)))
        reports.flush(nil)
        clock.advance(1)
        #expect(log.positions == [Self.p(4)])
    }

    @Test("a flush that can observe sends the top seen now at once, never the older waiting one")
    func flushObserved() {
        see(Self.p(4))
        reports.flush(observation(Self.p(6)))
        #expect(log.positions == [Self.p(6)])
        clock.advance(1)
        #expect(log.positions == [Self.p(6)])
    }

    @Test("a flush that cannot observe sends the waiting position once")
    func flushUnobservable() {
        reported(Self.p(4))
        see(Self.p(5))
        reports.flush(nil)
        #expect(log.positions == [Self.p(4), Self.p(5)])
        reports.flush(nil)
        clock.advance(1)
        #expect(log.positions == [Self.p(4), Self.p(5)])
    }

    @Test("a flush followed by the old wait's time sends once")
    func flushThenTimer() {
        see(Self.p(4))
        reports.flush(observation(Self.p(4)))
        #expect(log.positions == [Self.p(4)])
        clock.advance(1)
        #expect(log.positions == [Self.p(4)])
    }

    @Test("a flush does not flush the range: a waiting range keeps its delay")
    func flushLeavesRange() {
        see(Self.p(4), range: Self.r(4, 9))
        reports.flush(nil)
        #expect(log.ranges.isEmpty)
        clock.advance(0.12)
        #expect(log.ranges == [Self.r(4, 9)])
    }

    // MARK: Reset

    @Test("a dropped wait's old time never cuts the next wait short: after a return, a flush, a jump and a reset")
    func droppedWaitNeverFires() {
        // Each round: a wait begins at 0, is dropped at 0.1, the next begins at once; the old
        // position time (0.3) and range time (0.12) pass inside the next wait.
        let drops: [(ReaderListReports) -> Void] = [
            { $0.observe(ReaderListObservation(position: Self.p(4), range: Self.r(4, 9), bookEnd: nil)) },
            { $0.flush(nil) },
            {
                $0.jumped()
                $0.observe(ReaderListObservation(position: Self.p(4), range: Self.r(7, 12), bookEnd: nil))
            },
            { $0.reset() },
        ]
        for (index, drop) in drops.enumerated() {
            reports.reset()
            see(Self.p(4), range: Self.r(4, 9))
            clock.advance(1)
            see(Self.p(5), range: Self.r(5, 10))
            clock.advance(0.1)
            drop(reports)
            let positions = log.positions.count, ranges = log.ranges.count
            see(Self.p(6), range: Self.r(6, 11))
            clock.advance(0.1)
            #expect(log.ranges.count == ranges, "drop \(index)")
            clock.advance(0.1)
            #expect(log.positions.count == positions, "drop \(index)")
            clock.advance(1)
            #expect(log.positions.last == Self.p(6) && log.ranges.last == Self.r(6, 11), "drop \(index)")
        }
    }

    @Test("the next book's first range is reported even when it equals the old book's last one")
    func resetForgetsRange() {
        see(Self.p(4), range: Self.r(4, 9))
        clock.advance(1)
        reports.reset()
        see(Self.p(4), range: Self.r(4, 9))
        clock.advance(1)
        #expect(log.ranges == [Self.r(4, 9), Self.r(4, 9)])
    }

    @Test("reset cancels both waits and forgets what was reported")
    func resetCancels() {
        reported(Self.p(4))
        see(Self.p(5), range: Self.r(5, 10))
        reports.jumped()
        reports.reset()
        clock.advance(1)
        reports.flush(nil)
        #expect(log.positions == [Self.p(4)])
        #expect(log.ranges.isEmpty)
        // The old book's reported position is no reason to stay silent in the next one.
        see(Self.p(4), range: Self.r(5, 10))
        #expect(log.ranges.isEmpty, "the jump's at-once was dropped too")
        clock.advance(1)
        #expect(log.positions == [Self.p(4), Self.p(4)])
        #expect(log.ranges == [Self.r(5, 10)])
    }

    // MARK: Order and re-entry

    @Test("one observation reports the range, then the end of the book; a flush reports the position after them")
    func callbackOrder() {
        reports.jumped()
        see(Self.p(4), range: Self.r(4, 9), bookEnd: Self.atEnd)
        #expect(log.order == ["range", "bookEnd"])

        log.order = []
        reports.jumped()
        reports.flush(ReaderListObservation(position: Self.p(3), range: Self.r(3, 8), bookEnd: Self.notAtEnd))
        #expect(log.order == ["range", "bookEnd", "position"])
    }

    /// The owner may flush, or make the list observe again, from inside any callback: all of a
    /// report's state is written before its callback runs.
    @Test("a callback that observes and flushes the same place again from inside itself reports nothing twice")
    func reentry() {
        let seen = ReaderListObservation(position: Self.p(4), range: Self.r(4, 9), bookEnd: Self.atEnd)
        let (reports, log) = (reports, log)
        var again = 6  // bounded: a report repeated from inside itself would never end
        func reenter() {
            guard again > 0 else { return }
            again -= 1
            reports.observe(seen)
            reports.flush(seen)
        }
        let (onPosition, onRange, onBookEnd) = (reports.onPosition, reports.onRange, reports.onBookEnd)
        reports.onPosition = {
            onPosition?($0)
            reenter()
        }
        reports.onRange = {
            onRange?($0)
            reenter()
        }
        reports.onBookEnd = {
            onBookEnd?($0)
            reenter()
        }
        reports.jumped()
        reports.flush(seen)
        clock.advance(1)
        #expect(log.positions == [Self.p(4)])
        #expect(log.ranges == [Self.r(4, 9)])
        #expect(log.bookEnds == [true])
        #expect(again < 6, "precondition: a callback did re-enter")
    }
}

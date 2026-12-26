import Foundation
import Testing
@testable import MirrolitCore
import MirrolitCoreTestSupport

/// The library's one lock: bodies run one at a time in arrival order, and a cancelled waiter is
/// not dropped -- it runs in its turn and ends, so nothing behind it waits forever.
///
/// A waiter is started with `Task.immediate`: it runs on the test's thread up to its first
/// suspension before the start returns -- queued in the lock, or (with a broken lock) its body
/// already run -- so arrival order and "nothing ran yet" need no pause.
///
/// This relies on `AsyncMutex.lock()` deciding synchronously, with no hop before it queues the
/// continuation (nonisolated, an `NSLock` inside `withCheckedContinuation`), and on these tests being
/// nonisolated. A hop added there (an actor, a `Task.yield`) would let "nothing ran yet" pass
/// vacuously. `Task.immediate` needs macOS 26 / iOS 26: on an older macOS host both tests are
/// skipped.
@Suite struct LibraryLockTests {
    @available(macOS 26.0, iOS 26.0, *)
    @Test("bodies run one at a time, in arrival order")
    func oneAtATimeInOrder() async throws {
        let lock = LibraryLock()
        let log = CallLog()
        let gate = Gate()

        let first = Task {
            await lock.withLock {
                log.add("first in")
                await gate.wait()
                log.add("first out")
            }
        }
        await eventually { gate.reached }
        let second = Task.immediate { await lock.withLock { log.add("second") } }
        let third = Task.immediate { await lock.withLock { log.add("third") } }
        #expect(log.entries == ["first in"])

        gate.open()
        await first.value
        await second.value
        await third.value
        #expect(log.entries == ["first in", "first out", "second", "third"])
    }

    @available(macOS 26.0, iOS 26.0, *)
    @Test("a cancelled waiter runs in its turn and ends; the one behind it still gets the lock")
    func cancelledWaiterEnds() async throws {
        let lock = LibraryLock()
        let log = CallLog()
        let gate = Gate()

        let holder = Task { await lock.withLock { await gate.wait() } }
        await eventually { gate.reached }
        let waiter = Task.immediate { await lock.withLock { log.add("waiter cancelled: \(Task.isCancelled)") } }
        let behind = Task.immediate { await lock.withLock { log.add("behind") } }
        #expect(log.entries == [])
        waiter.cancel()
        // No signal: a waiter woken by its cancel would run its body on another thread, later; the
        // lock reports no waiter count to wait for (a production seam this branch does not add).
        await settle(.milliseconds(50))
        #expect(log.entries == [], "a cancelled waiter is not let in out of turn")

        gate.open()
        await holder.value
        await waiter.value
        await behind.value
        #expect(log.entries == ["waiter cancelled: true", "behind"])
    }
}

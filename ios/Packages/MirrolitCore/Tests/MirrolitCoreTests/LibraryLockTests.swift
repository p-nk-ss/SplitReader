import Foundation
import Testing
@testable import MirrolitCore
import MirrolitCoreTestSupport

/// The library's one lock: bodies run one at a time in arrival order, and a cancelled waiter is
/// not dropped -- it runs in its turn and ends, so nothing behind it waits forever.
@Suite struct LibraryLockTests {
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
        let second = Task { await lock.withLock { log.add("second") } }
        try await Task.sleep(for: .milliseconds(20))
        let third = Task { await lock.withLock { log.add("third") } }
        try await Task.sleep(for: .milliseconds(50))
        #expect(log.entries == ["first in"])

        gate.open()
        await first.value
        await second.value
        await third.value
        #expect(log.entries == ["first in", "first out", "second", "third"])
    }

    @Test("a cancelled waiter runs in its turn and ends; the one behind it still gets the lock")
    func cancelledWaiterEnds() async throws {
        let lock = LibraryLock()
        let log = CallLog()
        let gate = Gate()

        let holder = Task { await lock.withLock { await gate.wait() } }
        await eventually { gate.reached }
        let waiter = Task { await lock.withLock { log.add("waiter cancelled: \(Task.isCancelled)") } }
        try await Task.sleep(for: .milliseconds(20))
        let behind = Task { await lock.withLock { log.add("behind") } }
        try await Task.sleep(for: .milliseconds(20))
        waiter.cancel()
        try await Task.sleep(for: .milliseconds(50))
        #expect(log.entries == [], "a cancelled waiter is not let in out of turn")

        gate.open()
        await holder.value
        await waiter.value
        await behind.value
        #expect(log.entries == ["waiter cancelled: true", "behind"])
    }
}

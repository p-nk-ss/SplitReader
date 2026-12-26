import Foundation
import MirrolitCoreTestSupport
import Testing

/// The one bounded poll of the three test targets (`MirrolitCoreTestSupport.pollUntil`).
@Suite(.timeLimit(.minutes(1)))
struct PollUntilTests {
    @Test("a condition already true returns true at its first check, before any wait")
    func trueAtOnce() async {
        var checks = 0
        // An hour between checks: a wait before the first check would run into the suite's time limit.
        let held = await pollUntil(within: .seconds(3_600), every: .seconds(3_600)) {
            checks += 1
            return true
        }
        #expect(held)
        #expect(checks == 1)
    }

    @Test("a condition that becomes true later returns true")
    func trueLater() async {
        var checks = 0
        let held = await pollUntil {
            checks += 1
            return checks == 3
        }
        #expect(held)
        #expect(checks == 3)
    }

    @Test("a condition that never holds returns false once the bound has passed")
    func neverTrue() async {
        var checks = 0
        let clock = ContinuousClock()
        let start = clock.now
        let held = await pollUntil(within: .milliseconds(50)) {
            checks += 1
            return false
        }
        #expect(!held)
        #expect(clock.now - start >= .milliseconds(50))
        #expect(checks > 1, "it checked again while it waited")
    }

    @Test("the condition is evaluated on the caller's actor")
    @MainActor
    func onCallersActor() async {
        var offMain = 0
        var checks = 0
        let held = await pollUntil {
            if !onMainThread() { offMain += 1 }
            checks += 1
            return checks == 3
        }
        #expect(held)
        #expect(offMain == 0)
    }

    @Test("a cancelled caller gets one last check instead of the rest of the bound")
    func cancelledCaller() async {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            var checks = 0
            let held = await pollUntil(within: .seconds(2)) {
                checks += 1
                return false
            }
            return (held, checks)
        }
        let (held, checks) = await task.value
        #expect(!held)
        #expect(checks == 2, "the first check, then one last check when the wait threw")
    }
}

/// Synchronous, so it may ask the thread (`Thread.isMainThread` is unavailable in async code).
private func onMainThread() -> Bool { Thread.isMainThread }

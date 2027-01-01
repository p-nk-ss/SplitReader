import Foundation
import MirrolitCoreTestSupport
import Testing
@testable import Mirrolit

/// `TransientNotice` (the plan's "Differs from Android" 1): Android's `Toast.LENGTH_SHORT`, one text
/// at a time, announced to VoiceOver, on an injected clock.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct TransientNoticeTests {
    @Test("a text shows at once, is announced once, and goes 2 s after the call")
    func showsForTwoSeconds() async throws {
        let clock = TestClock()
        var announced: [String] = []
        let notice = TransientNotice(clock: clock, announce: { announced.append($0) })

        notice.show("Saved to dictionary")

        #expect(notice.text == "Saved to dictionary")
        #expect(announced == ["Saved to dictionary"])
        await eventually { clock.sleeperCount == 1 }

        clock.advance(by: .milliseconds(1900))
        // Still waiting: a timer due by now would have been woken by the advance.
        try #require(clock.sleeperCount == 1)
        #expect(notice.text == "Saved to dictionary")

        clock.advance(by: .milliseconds(200))
        await eventually { notice.text == nil }
        #expect(announced == ["Saved to dictionary"])
    }

    @Test("a second text replaces the first and is announced; the first's timer does not hide it")
    func secondReplaces() async throws {
        let clock = TestClock()
        var announced: [String] = []
        let notice = TransientNotice(clock: clock, announce: { announced.append($0) })
        notice.show("Saved to dictionary")
        await eventually { clock.sleeperCount == 1 }
        clock.advance(by: .milliseconds(1500))

        notice.show("Already in your dictionary")

        #expect(notice.text == "Already in your dictionary")
        #expect(announced == ["Saved to dictionary", "Already in your dictionary"])
        await eventually { clock.sleeperCount == 1 }

        clock.advance(by: .milliseconds(500))
        // No signal: time for a stale timer's hide to land. The first text's timer is a task the notice
        // keeps no handle to once replaced, so there is nothing to await (seam: the notice's timer task).
        await settle(.milliseconds(100))
        #expect(notice.text == "Already in your dictionary")

        clock.advance(by: .milliseconds(1400))
        try #require(clock.sleeperCount == 1)
        #expect(notice.text == "Already in your dictionary")

        clock.advance(by: .milliseconds(100))
        await eventually { notice.text == nil }
    }
}

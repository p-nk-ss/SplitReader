import Foundation
import MirrolitCore
import MirrolitCoreTestSupport
import Testing
@testable import MirrolitData

/// `appearanceUpdates()`: a consumer that stops while `updateAppearance` is yielding to it. The app's
/// one writer is on the main actor, but the type is thread-safe by contract. The runtime holds the
/// consumer task's status lock while its stream ends, and a yield that resumes that consumer takes the
/// same lock, so the stream's end must never wait for the lock the update yields under
/// (`StreamEndFlag`). Rounds of a writer and a consumer cancelled after 0…6 yields, bounded by a 30 s
/// poll on a positive (the rounds ended); on a regression the detached rounds and two pool threads
/// stay blocked for the rest of the process: acceptable for a failing run.
@Suite struct ReadingProgressManagerStreamEndTests {
    @Test("a consumer cancelled while updateAppearance yields to it ends, and the updates end")
    func cancelWhileUpdateYields() async {
        let finished = Counter()
        Task.detached {
            for round in 0..<3_000 {
                let manager = ReadingProgressManager(store: InMemoryKeyValueStore())
                let consumer = Task.detached { for await _ in manager.appearanceUpdates() {} }
                let writer = Task.detached {
                    for i in 0..<20 {
                        manager.updateAppearance { var a = $0; a.textSize = i % 2 == 0 ? 18 : 20; return a }
                    }
                }
                for _ in 0..<(round % 7) { await Task.yield() }
                consumer.cancel()
                await writer.value
                await consumer.value
            }
            finished.add()
        }
        let ended = await pollUntil(within: .seconds(30), every: .milliseconds(20)) { finished.value == 1 }
        #expect(ended, "the rounds never ended: a stream's end and an update wait for each other")
    }
}

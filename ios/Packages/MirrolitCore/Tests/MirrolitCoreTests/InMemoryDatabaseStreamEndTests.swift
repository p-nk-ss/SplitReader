import Foundation
import Testing
import MirrolitCore
import MirrolitCoreTestSupport

/// A consumer that stops while a write is yielding to it (seen in the app's tests, 2026-12-26: the
/// Words screen cancels its displayed stream from a reaction to the write's first yield). The runtime
/// holds the consumer task's status lock while its stream ends, and a yield that resumes that consumer
/// takes the same lock: a stream's end must therefore never wait for a lock that a write holds while
/// it yields, or the two threads wait for each other for ever. One scenario per library fake that
/// yields under its own lock: the stored data (`InMemoryDatabase`), the entitlement, the appearance.
///
/// Each scenario is probabilistic (rounds of a writer and a consumer cancelled after 0…6 yields) and
/// bounded by a 30 s poll on a positive (the rounds ended). On a regression the detached rounds and two
/// pool threads stay blocked for the rest of the process: acceptable for a failing run.
@Suite struct InMemoryDatabaseStreamEndTests {
    private static func word(_ text: String) -> SavedWord {
        SavedWord(
            word: text, sourceLang: "en", targetLang: "de", translation: "t", bookUri: nil, bookTitle: "B",
            chapterIndex: 0, paragraphIndex: 0, contextSnippet: "", savedAt: 0)
    }

    /// Runs `rounds` rounds detached; true when they all ended within 30 s.
    private static func rounds(
        _ count: Int, _ round: @escaping @Sendable (Int) async -> Void
    ) async -> Bool {
        let finished = Counter()
        Task.detached {
            for i in 0..<count { await round(i) }
            finished.add()
        }
        return await pollUntil(within: .seconds(30), every: .milliseconds(20)) { finished.value == 1 }
    }

    /// One round: `consumer` iterates, `writer` writes, and the consumer is cancelled mid-writes.
    private static func cancelMidWrites(
        _ round: Int, consume: @escaping @Sendable () async -> Void, write: @escaping @Sendable () async -> Void
    ) async {
        let consumer = Task.detached { await consume() }
        let writer = Task.detached { await write() }
        for _ in 0..<(round % 7) { await Task.yield() }
        consumer.cancel()
        await writer.value
        await consumer.value
    }

    @Test("the stored data: a consumer cancelled while writes yield to it ends, and the writes end")
    func cancelWhileWritesYield() async {
        let ended = await Self.rounds(3_000) { round in
            let repository = FakeSavedWordRepository()
            await Self.cancelMidWrites(round, consume: { for await _ in repository.observeAll() {} }) {
                for i in 0..<20 { _ = try? await repository.insertIfAbsent(Self.word("w\(round)-\(i)")) }
            }
        }
        #expect(ended, "the rounds never ended: a stream's end and a write wait for each other")
    }

    @Test("the entitlement: a consumer cancelled while setPremium yields to it ends, and the writes end")
    func entitlementCancelWhileWritesYield() async {
        let ended = await Self.rounds(3_000) { round in
            let entitlement = FakeEntitlement()
            await Self.cancelMidWrites(round, consume: { for await _ in entitlement.premiumUpdates() {} }) {
                for i in 0..<20 { entitlement.setPremium(i % 2 == 0) }
            }
        }
        #expect(ended, "the rounds never ended: a stream's end and a write wait for each other")
    }

    @Test("the appearance: a consumer cancelled while updateAppearance yields to it ends, and the writes end")
    func appearanceCancelWhileWritesYield() async {
        let ended = await Self.rounds(3_000) { round in
            let preferences = FakeReadingPreferences()
            await Self.cancelMidWrites(round, consume: { for await _ in preferences.appearanceUpdates() {} }) {
                for i in 0..<20 {
                    preferences.updateAppearance { var a = $0; a.textSize = i % 2 == 0 ? 18 : 20; return a }
                }
            }
        }
        #expect(ended, "the rounds never ended: a stream's end and a write wait for each other")
    }
}

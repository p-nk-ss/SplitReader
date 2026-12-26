import Foundation
import Testing
import MirrolitCore
import MirrolitCoreTestSupport

/// A consumer that stops while a write is yielding to it (seen in the app's tests, 2026-12-26: the
/// Words screen cancels its displayed stream from a reaction to the write's first yield). The runtime
/// holds the consumer task's status lock while its stream ends, and a yield that resumes that consumer
/// takes the same lock: a stream's end must therefore never wait for the database lock that a write
/// holds while it yields, or the two threads wait for each other for ever.
@Suite struct InMemoryDatabaseStreamEndTests {
    private static func word(_ text: String) -> SavedWord {
        SavedWord(
            word: text, sourceLang: "en", targetLang: "de", translation: "t", bookUri: nil, bookTitle: "B",
            chapterIndex: 0, paragraphIndex: 0, contextSnippet: "", savedAt: 0)
    }

    @Test("a consumer cancelled while writes yield to it ends, and the writes end: no deadlock")
    func cancelWhileWritesYield() async {
        let finished = Counter()
        // Run detached: a deadlock blocks two pool threads for good, and the poll below still reports it.
        Task.detached {
            for round in 0..<3_000 {
                let repository = FakeSavedWordRepository()
                let consumer = Task.detached { for await _ in repository.observeAll() {} }
                let writer = Task.detached {
                    for i in 0..<20 { _ = try? await repository.insertIfAbsent(Self.word("w\(round)-\(i)")) }
                }
                for _ in 0..<(round % 7) { await Task.yield() }
                consumer.cancel()
                await writer.value
                await consumer.value
            }
            finished.add()
        }
        let ended = await pollUntil(within: .seconds(30), every: .milliseconds(20)) { finished.value == 1 }
        #expect(ended, "the rounds never ended: a stream's end and a write wait for each other")
    }
}

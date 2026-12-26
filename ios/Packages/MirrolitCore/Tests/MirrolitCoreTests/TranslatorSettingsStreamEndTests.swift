import Foundation
import Testing
@testable import MirrolitCore
import MirrolitCoreTestSupport

/// `configUpdates()`: a consumer that stops while a command's publish is yielding to it. The runtime
/// holds the consumer task's status lock while its stream ends, and a yield that resumes that consumer
/// takes the same lock, so the stream's end must never wait for the lock the publish yields under
/// (`StreamEndFlag`). Rounds of a writer and a consumer cancelled after 0…6 yields, bounded by a 30 s
/// poll on a positive (the rounds ended); on a regression the detached rounds and two pool threads
/// stay blocked for the rest of the process: acceptable for a failing run.
@Suite struct TranslatorSettingsStreamEndTests {
    @Test("a consumer cancelled while a command publishes to it ends, and the commands end")
    func cancelWhilePublishYields() async {
        let finished = Counter()
        Task.detached {
            for round in 0..<3_000 {
                let prefs = FakeReadingPreferences(translatorName: TranslationProvider.quickTranslate.rawValue)
                let settings = TranslatorSettingsImpl(
                    keys: FakeKeyStore(), endpoints: FakeEndpointStore(), usage: FakeUsageStats(),
                    prefs: prefs, providers: [:]
                )
                let consumer = Task.detached { for await _ in settings.configUpdates() {} }
                let writer = Task.detached {
                    for i in 0..<20 { await settings.select(i % 2 == 0 ? .deepl : .azure) }
                }
                for _ in 0..<(round % 7) { await Task.yield() }
                consumer.cancel()
                await writer.value
                await consumer.value
                #expect(settings.subscriberCount == 0, "an ended consumer is never counted")
            }
            finished.add()
        }
        let ended = await pollUntil(within: .seconds(30), every: .milliseconds(20)) { finished.value == 1 }
        #expect(ended, "the rounds never ended: a stream's end and a publish wait for each other")
    }
}

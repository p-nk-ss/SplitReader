import Foundation
import MirrolitCore
import MirrolitCoreTestSupport
import Testing
@testable import MirrolitData

/// `installed()`: a consumer that stops while `setInstalled` is yielding to it. The runtime holds the
/// consumer task's status lock while its stream ends, and a yield that resumes that consumer takes the
/// same lock, so the stream's end must never wait for the lock the publish yields under
/// (`StreamEndFlag`). Rounds of a writer and a consumer cancelled after 0…6 yields, bounded by a 30 s
/// poll on a positive (the rounds ended); on a regression the detached rounds and two pool threads
/// stay blocked for the rest of the process: acceptable for a failing run.
@Suite struct BergamotModelStoreStreamEndTests {
    @Test("a consumer cancelled while the installed list is published to it ends, and the publishes end")
    func cancelWhilePublishYields() async {
        let one = [InstalledPack(pair: BergamotModelStoreTests.enRu, bytes: 1)]
        let finished = Counter()
        Task.detached {
            for round in 0..<3_000 {
                // Never scanned: the list is known before the first stream, so `installed()` starts no scan.
                let store = BergamotModelStore(
                    rootDir: URL(fileURLWithPath: "/var/empty/mirrolit-stream-end-test", isDirectory: true),
                    manifest: BergamotModelStoreTests.manifest(), fetcher: BergamotModelStoreTests.fetcher())
                store.setInstalled([])
                let consumer = Task.detached { for await _ in store.installed() {} }
                let writer = Task.detached {
                    for i in 0..<20 { store.setInstalled(i % 2 == 0 ? one : []) }
                }
                for _ in 0..<(round % 7) { await Task.yield() }
                consumer.cancel()
                await writer.value
                await consumer.value
            }
            finished.add()
        }
        let ended = await pollUntil(within: .seconds(30), every: .milliseconds(20)) { finished.value == 1 }
        #expect(ended, "the rounds never ended: a stream's end and a publish wait for each other")
    }
}

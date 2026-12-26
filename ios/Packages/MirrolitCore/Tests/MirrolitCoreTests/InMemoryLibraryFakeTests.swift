import Foundation
import Testing
@testable import MirrolitCore
import MirrolitCoreTestSupport

/// The library fake's own test switch `quietUntilPut` (no real counterpart, so no contract
/// scenario): a stream made before the first write delivers nothing until a write, and a stream
/// subscribing while the first `put` runs on another thread still hears of that put.
@Suite struct InMemoryLibraryFakeTests {
    @Test("quietUntilPut: a stream made first gets nothing until the first put, then the list")
    func quietUntilFirstPut() async {
        let library = FakeBookLibraryRepository(quietUntilPut: true)
        let lists = Lists(library.getAllBooks())
        defer { lists.stop() }
        await Task.yield()
        #expect(lists.values.isEmpty, "nothing before a write")

        library.put("a")
        await eventually { lists.values.map { $0.map(\.uri) } == [["a"]] }
    }

    /// A stress scenario, not a deterministic one: the race is between two threads (the subscription
    /// deciding whether to deliver a first list, and the first `put` clearing the switch and telling
    /// the registered streams), and no seam exists between them from a test. On a correct fake every
    /// run passes; on one that decides the first list outside the database lock a run fails when the
    /// put lands between the decision and the registration.
    @Test("quietUntilPut (stress): a stream subscribing while the first put runs on another thread hears of it")
    func subscribeDuringFirstPut() async {
        for _ in 0..<200 {
            let library = FakeBookLibraryRepository(quietUntilPut: true)
            async let subscribed = Task.detached { Lists(library.getAllBooks()) }.value
            async let put: Void = Task.detached { library.put("a") }.value
            let lists = await subscribed
            await put
            await eventually { lists.values.last?.map(\.uri) == ["a"] }
            lists.stop()
        }
    }
}

/// Collects a stream's lists until stopped.
private final class Lists: @unchecked Sendable {
    private let lock = NSLock()
    private var received: [[LibraryBook]] = []
    private var task: Task<Void, Never>?

    init(_ stream: AsyncStream<[LibraryBook]>) {
        let task = Task { [weak self] in
            for await list in stream { self?.append(list) }
        }
        lock.withLock { self.task = task }
    }

    private func append(_ list: [LibraryBook]) { lock.withLock { received.append(list) } }
    var values: [[LibraryBook]] { lock.withLock { received } }
    func stop() { lock.withLock { task }?.cancel() }
}

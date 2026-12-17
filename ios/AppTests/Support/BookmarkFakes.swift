import Foundation
import MirrolitCore
@testable import Mirrolit

/// An in-memory `BookmarkRepository` (after Data's `BookmarkRepositoryImpl`): `add` inserts only
/// when no bookmark is at those coordinates, `remove` deletes every one there. Every call is
/// recorded in order when it arrives, before the gate. With `writeGate`, a write waits for it;
/// with `writeFailure`, a write throws it and changes nothing. A stream gets the current list
/// first, then every change; `endStreams` ends every stream open now.
final class FakeBookmarkRepository: BookmarkRepository, @unchecked Sendable {
    enum Call: Equatable {
        case add(String, Int, Int)
        case remove(String, Int, Int)
    }

    private let lock = NSLock()
    private var stored: [Bookmark] = []
    private var recorded: [Call] = []
    private var nextId: Int64 = 1
    private var subscribers: [UUID: (uri: String, continuation: AsyncStream<[Bookmark]>.Continuation)] = [:]
    private var terminated = 0
    private var gate: Gate?
    private var failure: (any Error)?

    var calls: [Call] { lock.withLock { recorded } }
    var writeGate: Gate? {
        get { lock.withLock { gate } }
        set { lock.withLock { gate = newValue } }
    }
    var writeFailure: (any Error)? {
        get { lock.withLock { failure } }
        set { lock.withLock { failure = newValue } }
    }
    /// How many streams have ended (cancelled or finished).
    var streamsTerminated: Int { lock.withLock { terminated } }

    /// Puts `bookmarks` in place of what is stored and tells every stream.
    func seed(_ bookmarks: [Bookmark]) {
        lock.withLock {
            stored = bookmarks
            nextId = (bookmarks.map(\.id).max() ?? 0) + 1
        }
        publish()
    }

    func endStreams() {
        let continuations = lock.withLock { subscribers.values.map(\.continuation) }
        continuations.forEach { $0.finish() }
    }

    func observeForBook(_ uri: String) -> AsyncStream<[Bookmark]> {
        let (stream, continuation) = AsyncStream.makeStream(of: [Bookmark].self)
        let id = UUID()
        continuation.onTermination = { [weak self] _ in
            guard let self else { return }
            lock.withLock {
                subscribers[id] = nil
                terminated += 1
            }
        }
        let current = lock.withLock { () -> [Bookmark] in
            subscribers[id] = (uri, continuation)
            return list(for: uri)
        }
        continuation.yield(current)
        return stream
    }

    func add(_ bookUri: String, chapterIndex: Int, paragraphIndex: Int) async throws {
        try await write(.add(bookUri, chapterIndex, paragraphIndex)) {
            guard !stored.contains(where: {
                $0.bookUri == bookUri && $0.chapterIndex == chapterIndex && $0.paragraphIndex == paragraphIndex
            }) else { return }
            stored.append(Bookmark(
                id: nextId, bookUri: bookUri, chapterIndex: chapterIndex, paragraphIndex: paragraphIndex,
                label: nil, createdAt: 0))
            nextId += 1
        }
    }

    func remove(_ bookUri: String, chapterIndex: Int, paragraphIndex: Int) async throws {
        try await write(.remove(bookUri, chapterIndex, paragraphIndex)) {
            stored.removeAll {
                $0.bookUri == bookUri && $0.chapterIndex == chapterIndex && $0.paragraphIndex == paragraphIndex
            }
        }
    }

    private func write(_ call: Call, _ change: () -> Void) async throws {
        let gate = lock.withLock { () -> Gate? in
            recorded.append(call)
            return self.gate
        }
        if let gate { await gate.wait() }
        try lock.withLock {
            if let failure { throw failure }
            change()
        }
        publish()
    }

    /// Ordered by chapter, then paragraph (the Data query's order). Called under the lock.
    private func list(for uri: String) -> [Bookmark] {
        stored.filter { $0.bookUri == uri }
            .sorted { ($0.chapterIndex, $0.paragraphIndex) < ($1.chapterIndex, $1.paragraphIndex) }
    }

    private func publish() {
        let updates = lock.withLock { subscribers.values.map { ($0.continuation, list(for: $0.uri)) } }
        updates.forEach { $0.0.yield($0.1) }
    }
}

/// A bookmark at (chapter, paragraph) of `uri` (by default `ReaderHarness.uri`).
func bookmark(_ id: Int64, _ chapter: Int, _ paragraph: Int, uri: String = "test-book") -> Bookmark {
    Bookmark(id: id, bookUri: uri, chapterIndex: chapter, paragraphIndex: paragraph, label: nil, createdAt: 0)
}

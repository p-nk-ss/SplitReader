import Foundation
import MirrolitData
import Synchronization

/// Serves gzip bodies by URL in 1,024-byte chunks, as `BergamotModelStoreTest.kt`'s `FakeFetcher`:
/// records every call's URL and offset, can cut one transfer, replace the model's body once, ignore
/// `Range`, report the expected length, and pause at a chunk until the test opens a gate. It
/// answers a range past the end with 416 and a range it ignores with `RangeNotSupported`, like
/// `URLSessionPackFetcher` in front of a real server.
final class FakePackFetcher: PackFetcher {
    static let chunkSize = 1024

    private struct State {
        var bodies: [String: Data]
        /// Cut (before handing over the chunk that holds this byte of the call) once; -1 = never.
        var cutAfter: Int64
        /// Served once for the model instead of its body.
        var modelOnce: Data?
        var urls: [String] = []
        var offsets: [Int64] = []
        var pauses: [(suffix: String, chunk: Int, gate: ReachGate)] = []
        var hooks: [(suffix: String, chunk: Int, action: @Sendable () -> Void)] = []
        /// Thrown, one per call and in order, by the next fetches of a URL ending with the key.
        var failures: [String: [any Error]] = [:]
    }

    private let state: Mutex<State>
    private let ignoresRange: Bool
    private let reportsLength: Bool
    /// Reported to `onStart` instead of the real remaining length, when set.
    private let reportedLength: Int64?

    init(bodies: [String: Data], cutAfter: Int64 = -1, modelOnce: Data? = nil,
         ignoresRange: Bool = false, reportsLength: Bool = false, reportedLength: Int64? = nil) {
        state = Mutex(State(bodies: bodies, cutAfter: cutAfter, modelOnce: modelOnce))
        self.ignoresRange = ignoresRange
        self.reportsLength = reportsLength
        self.reportedLength = reportedLength
    }

    /// The next fetches of a URL ending with `suffix` throw `errors`, one per call, before any byte.
    func fail(_ suffix: String, with errors: [any Error]) {
        state.withLock { $0.failures[suffix, default: []] += errors }
    }

    var urls: [String] { state.withLock { $0.urls } }
    var offsets: [Int64] { state.withLock { $0.offsets } }

    func fetches(endingWith suffix: String) -> Int { urls.filter { $0.hasSuffix(suffix) }.count }

    /// The next fetch of a URL ending with `suffix` waits before handing over chunk `chunk` until the
    /// returned gate opens (once); after the gate it checks its task's cancellation.
    func pause(_ suffix: String, atChunk chunk: Int) -> ReachGate {
        let gate = ReachGate()
        state.withLock { $0.pauses.append((suffix, chunk, gate)) }
        return gate
    }

    /// Runs `action` once, before chunk `chunk` of the next fetch of a URL ending with `suffix`.
    func before(_ suffix: String, chunk: Int, _ action: @escaping @Sendable () -> Void) {
        state.withLock { $0.hooks.append((suffix, chunk, action)) }
    }

    func fetch(_ url: URL, offset: Int64, onStart: @Sendable (_ expectedLength: Int64?) -> Void,
               onChunk: @Sendable (Data) async throws -> Void) async throws -> Int64 {
        let key = url.absoluteString
        let body: Data = try state.withLock { state in
            state.urls.append(key)
            state.offsets.append(offset)
            if let suffix = state.failures.keys.first(where: { key.hasSuffix($0) && !state.failures[$0]!.isEmpty }) {
                throw state.failures[suffix]!.removeFirst()
            }
            guard var body = state.bodies[key] else { throw PackHTTPError(status: 404, url: url) }
            if key.hasSuffix("m.gz"), let once = state.modelOnce {
                state.modelOnce = nil
                body = once
            }
            return body
        }
        if offset > 0 && ignoresRange { throw RangeNotSupported() }
        if offset > 0 && offset >= Int64(body.count) { throw PackHTTPError(status: 416, url: url) }
        onStart(reportedLength ?? (reportsLength ? Int64(body.count) - offset : nil))
        var sent: Int64 = 0
        var index = Int(offset)
        var chunk = 0
        while index < body.count {
            let count = min(Self.chunkSize, body.count - index)
            let (gate, action, cut) = state.withLock { state -> (ReachGate?, (@Sendable () -> Void)?, Bool) in
                var gate: ReachGate?
                if let i = state.pauses.firstIndex(where: { key.hasSuffix($0.suffix) && $0.chunk == chunk }) {
                    gate = state.pauses.remove(at: i).gate
                }
                var action: (@Sendable () -> Void)?
                if let i = state.hooks.firstIndex(where: { key.hasSuffix($0.suffix) && $0.chunk == chunk }) {
                    action = state.hooks.remove(at: i).action
                }
                let cut = state.cutAfter >= 0 && state.cutAfter <= sent + Int64(count) - 1
                if cut { state.cutAfter = -1 }
                return (gate, action, cut)
            }
            if let gate {
                await gate.reach()
                try Task.checkCancellation()
            }
            action?()
            if cut { throw URLError(.networkConnectionLost) }
            try await onChunk(body.subdata(in: index..<(index + count)))
            index += count
            sent += Int64(count)
            chunk += 1
            // As a socket read does, so concurrent callers interleave.
            await Task.yield()
        }
        return sent
    }
}

/// A one-shot gate: `reach()` suspends until `open()`; `reached()` waits until someone is at it.
final class ReachGate: Sendable {
    private struct State {
        var isOpen = false
        var isReached = false
        var waiting: [CheckedContinuation<Void, Never>] = []
        var watchers: [(id: UUID, continuation: CheckedContinuation<Void, Never>)] = []
    }

    private let state = Mutex(State())

    func reach() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let (open, watchers) = state.withLock { state -> (Bool, [CheckedContinuation<Void, Never>]) in
                state.isReached = true
                let watchers = state.watchers.map(\.continuation)
                state.watchers = []
                if !state.isOpen { state.waiting.append(continuation) }
                return (state.isOpen, watchers)
            }
            watchers.forEach { $0.resume() }
            if open { continuation.resume() }
        }
    }

    /// Ends early if the waiting task is cancelled (a test's time limit).
    func reached() async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let already = state.withLock { state -> Bool in
                    if !state.isReached && !Task.isCancelled { state.watchers.append((id, continuation)) }
                    return state.isReached || Task.isCancelled
                }
                if already { continuation.resume() }
            }
        } onCancel: {
            let removed = state.withLock { state -> CheckedContinuation<Void, Never>? in
                guard let index = state.watchers.firstIndex(where: { $0.id == id }) else { return nil }
                return state.watchers.remove(at: index).continuation
            }
            removed?.resume()
        }
    }

    func open() {
        let waiting = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.isOpen = true
            let waiting = state.waiting
            state.waiting = []
            return waiting
        }
        waiting.forEach { $0.resume() }
    }
}

/// A clock the test moves by hand (the store's stall rule).
final class ManualClock: Clock, Sendable {
    struct Instant: InstantProtocol {
        let offset: Duration
        func advanced(by duration: Duration) -> Instant { Instant(offset: offset + duration) }
        func duration(to other: Instant) -> Duration { other.offset - offset }
        static func < (lhs: Instant, rhs: Instant) -> Bool { lhs.offset < rhs.offset }
    }

    private let current = Mutex(Duration.zero)

    var now: Instant { Instant(offset: current.withLock { $0 }) }
    var minimumResolution: Duration { .zero }

    func advance(by duration: Duration) { current.withLock { $0 += duration } }

    func sleep(until deadline: Instant, tolerance: Duration?) async throws {
        try Task.checkCancellation()   // not used by the store
    }
}

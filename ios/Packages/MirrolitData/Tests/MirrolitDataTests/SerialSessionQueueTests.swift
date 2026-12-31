import Foundation
import MirrolitCore
import Synchronization
import Testing
@testable import MirrolitData

/// A session of the fake world: deliberately not `Sendable`, like Apple's.
final class FakeSession {
    let key: String
    let serial: Int

    init(key: String, serial: Int) {
        self.key = key
        self.serial = serial
    }
}

/// Makes sessions and runs calls on them as scripted: answers ("<text>→<key>#<serial>"), fails, or
/// holds until `release`. Records creation, the order of calls, how many ran at once and the
/// priority each ran at.
final class FakeSessionWorld: Sendable {
    enum Behaviour: Sendable { case answer, fail, hold }

    struct Boom: Error, Equatable {}

    private struct State {
        var serial = 0
        var made: [String] = []
        var calls: [String] = []
        var running = 0
        var maxRunning = 0
        var priorities: [TaskPriority] = []
        var behaviours: [String: Behaviour] = [:]
        var held: [String: CheckedContinuation<String, any Error>] = [:]
        var cancelled: [String] = []
    }

    private let state = Mutex(State())
    private let began = AsyncStream<String>.makeStream()

    /// Yields a call's text once it runs (for a held call: once it is waiting).
    var started: AsyncStream<String> { began.stream }
    var made: [String] { state.withLock { $0.made } }
    var calls: [String] { state.withLock { $0.calls } }
    var running: Int { state.withLock { $0.running } }
    var maxRunning: Int { state.withLock { $0.maxRunning } }
    /// Held calls whose task was cancelled (they stay held: a call that does not listen).
    var cancelled: [String] { state.withLock { $0.cancelled } }
    var priorities: [TaskPriority] { state.withLock { $0.priorities } }

    func script(_ text: String, _ behaviour: Behaviour) { state.withLock { $0.behaviours[text] = behaviour } }

    func make(_ key: String) -> FakeSession {
        state.withLock { state in
            state.serial += 1
            state.made.append("\(key)#\(state.serial)")
            return FakeSession(key: key, serial: state.serial)
        }
    }

    func run(_ session: FakeSession, _ text: String) async throws -> String {
        let name = "\(session.key)#\(session.serial)"
        let behaviour = state.withLock { state -> Behaviour in
            state.calls.append("\(text)@\(name)")
            state.running += 1
            state.maxRunning = max(state.maxRunning, state.running)
            state.priorities.append(Task.currentPriority)
            return state.behaviours[text] ?? .answer
        }
        defer { state.withLock { $0.running -= 1 } }
        switch behaviour {
        case .answer:
            began.continuation.yield(text)
            return "\(text)→\(name)"
        case .fail:
            began.continuation.yield(text)
            throw Boom()
        case .hold:
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    state.withLock { $0.held[text] = continuation }
                    began.continuation.yield(text)
                }
            } onCancel: {
                state.withLock { $0.cancelled.append(text) }
            }
        }
    }

    /// Ends a held call (possibly late: after its caller was already released).
    func release(_ text: String, with result: Result<String, any Error>) {
        let continuation = state.withLock { $0.held.removeValue(forKey: text) }
        continuation?.resume(with: result)
    }
}

/// The queue that owns System's sessions, over a fake session (Task 4 review, findings 1 and 2):
/// order, no overlap, sessions per key, cancellation, the deadline, and finish. A double resume of
/// any continuation would trap the test process; the late answers below check that it never happens.
/// Every answer is awaited through `settled`, so a caller left waiting fails the test within 5 s.
struct SerialSessionQueueTests {
    private typealias Outcome = Result<String, any Error>?

    private let world = FakeSessionWorld()
    private let sleeper = FakeSleeper()

    private func makeQueue() -> SerialSessionQueue<String, FakeSession> {
        let world = world, sleeper = sleeper
        return SerialSessionQueue(
            deadline: .seconds(60),
            sleep: { try await sleeper.sleep($0) },
            make: { world.make($0) },
            run: { session, text in try await world.run(session, text) })
    }

    private func start(_ queue: SerialSessionQueue<String, FakeSession>, _ text: String, _ key: String,
                       priority: TaskPriority? = nil) -> Task<String, any Error> {
        Task(priority: priority) { try await queue.perform(text, key: key) }
    }

    private func ask(_ queue: SerialSessionQueue<String, FakeSession>, _ text: String, _ key: String) async -> Outcome {
        await settled(start(queue, text, key))
    }

    @Test("jobs run one at a time in the order asked, never two at once, also across pairs")
    func serialInOrder() async throws {
        world.script("a", .hold)
        world.script("b", .hold)
        let queue = makeQueue()
        var started = world.started.makeAsyncIterator()

        let a = start(queue, "a", "K1")
        #expect(await started.next() == "a")
        let b = start(queue, "b", "K2")
        await waitUntil { queue.queuedCount == 1 }
        let c = start(queue, "c", "K1")
        await waitUntil { queue.queuedCount == 2 }
        #expect(world.calls == ["a@K1#1"])

        world.release("a", with: .success("A"))
        #expect(await started.next() == "b")
        #expect(world.calls == ["a@K1#1", "b@K2#2"])
        world.release("b", with: .success("B"))

        #expect(await settled(a).value() == "A")
        #expect(await settled(b).value() == "B")
        #expect(await settled(c).value() == "c→K1#1")
        #expect(world.calls == ["a@K1#1", "b@K2#2", "c@K1#1"])
        #expect(world.maxRunning == 1)
    }

    @Test("one session per key, made on first use and reused")
    func sessionPerKey() async {
        let queue = makeQueue()

        #expect(await ask(queue, "x", "K1").value() == "x→K1#1")
        #expect(await ask(queue, "y", "K2").value() == "y→K2#2")
        #expect(await ask(queue, "z", "K1").value() == "z→K1#1")
        #expect(world.made == ["K1#1", "K2#2"])
    }

    @Test("a failed call's error reaches the caller unchanged; its session is dropped and remade next time")
    func droppedAfterError() async {
        world.script("f", .fail)
        let queue = makeQueue()

        #expect(await ask(queue, "f", "K1").error() is FakeSessionWorld.Boom)
        #expect(await ask(queue, "g", "K1").value() == "g→K1#2")
        #expect(world.made == ["K1#1", "K1#2"])
    }

    @Test("a caller cancelled before its job starts gets CancellationError at once; the job is skipped")
    func cancelledBeforeStart() async throws {
        world.script("a", .hold)
        let queue = makeQueue()
        var started = world.started.makeAsyncIterator()

        let a = start(queue, "a", "K1")
        #expect(await started.next() == "a")
        let b = start(queue, "b", "K1")
        await waitUntil { queue.queuedCount == 1 }
        b.cancel()

        #expect(await settled(b).error() is CancellationError)  // while "a" still runs
        #expect(world.running == 1)

        world.release("a", with: .success("A"))
        #expect(await settled(a).value() == "A")
        #expect(await ask(queue, "c", "K1").value() == "c→K1#1")
        #expect(world.calls == ["a@K1#1", "c@K1#1"])
    }

    /// "a" (K1) runs held, "b" waits behind it, and "a"'s caller is cancelled: released at once, "a"
    /// still running, "b" not started, the second for "a" to return begun.
    private func cancelRunning(_ queue: SerialSessionQueue<String, FakeSession>, nextKey: String) async -> Task<String, any Error> {
        world.script("a", .hold)
        var started = world.started.makeAsyncIterator()
        let a = start(queue, "a", "K1")
        #expect(await started.next() == "a")
        await waitUntil { sleeper.pendingCount == 1 }
        let b = start(queue, "b", nextKey)
        await waitUntil { queue.queuedCount == 1 }
        a.cancel()
        #expect(await settled(a).error() is CancellationError)
        await waitUntil { sleeper.pendingCount == 2 }
        #expect(sleeper.durations == [.seconds(60), .seconds(1)])
        #expect(world.running == 1)
        #expect(world.calls == ["a@K1#1"], "the next job did not wait for the call to return")
        return b
    }

    /// Review N-1, 2026-12-31: a series of word taps made a new session for every translation after it.
    @Test("a cancelled call that returns within a second: its answer reaches nobody, and the next job goes on with the same session")
    func cancelledReturnsInTime() async {
        let queue = makeQueue()
        let b = await cancelRunning(queue, nextKey: "K1")

        world.release("a", with: .success("late"))
        #expect(await settled(b).value() == "b→K1#1")
        #expect(world.made == ["K1#1"])
        #expect(world.cancelled.isEmpty)
        await waitUntil { sleeper.pendingCount == 0 }
        #expect(sleeper.pendingCount == 0, "a limit of a call that has returned goes on")
    }

    @Test("a cancelled call that fails within the second still loses its session")
    func cancelledFailsInTime() async {
        let queue = makeQueue()
        let b = await cancelRunning(queue, nextKey: "K1")

        world.release("a", with: .failure(FakeSessionWorld.Boom()))
        #expect(await settled(b).value() == "b→K1#2")
        #expect(world.cancelled.isEmpty)
    }

    /// Review I-2, 2026-12-31: a new pair waited up to 60 s behind the old pair's call.
    @Test("a cancelled call still busy after the second, or at its own 60 s limit, is abandoned: the next job starts on a fresh session; the late answer reaches nobody",
          arguments: [Duration.seconds(1), .seconds(60)])
    func cancelledAbandoned(limit: Duration) async {
        let queue = makeQueue()
        let b = await cancelRunning(queue, nextKey: "K2")

        sleeper.fire(limit)
        #expect(await settled(b).value() == "b→K2#2")
        #expect(world.running == 1)  // all of it while "a" is still stuck
        #expect(world.cancelled == ["a"], "the abandoned call was not told to stop")
        await waitUntil { sleeper.pendingCount == 0 }
        #expect(sleeper.pendingCount == 0, "a limit of the abandoned call goes on")
        #expect(await ask(queue, "c", "K1").value() == "c→K1#3", "the abandoned session was used again")

        world.release("a", with: .success("late"))
        await waitUntil { world.running == 0 }
        // No signal for the abandoned task's end (as in `deadline`).
        await settle(.milliseconds(50))
        #expect(await ask(queue, "d", "K1").value() == "d→K1#3")
        #expect(world.calls == ["a@K1#1", "b@K2#2", "c@K1#3", "d@K1#3"])
    }

    @Test("past the deadline the caller gets unavailable; the stuck task is abandoned, a fresh one serves on")
    func deadline() async throws {
        world.script("a", .hold)
        let queue = makeQueue()
        var started = world.started.makeAsyncIterator()
        var sleeps = sleeper.sleepsBegun.makeAsyncIterator()

        let a = start(queue, "a", "K1")
        #expect(await started.next() == "a")
        #expect(await sleeps.next() == .seconds(60))
        let b = start(queue, "b", "K1")
        await waitUntil { queue.queuedCount == 1 }
        // A queued job's deadline has not started: only the running one's sleeps.
        #expect(sleeper.pendingCount == 1)

        sleeper.fireAll()

        #expect(await settled(a).error() as? SystemTranslationUnavailableError == .init(.timedOut))
        #expect(await settled(b).value() == "b→K1#2")  // a fresh task, a fresh session
        #expect(world.running == 1)  // "a" is still stuck

        // The stuck call ends late; the abandoned task must then stop, not serve on with its session.
        world.release("a", with: .success("late"))
        await waitUntil { world.running == 0 }
        // No signal: the abandoned task goes on after its session call on its own thread, and the
        // queue reports nothing when it has given up (a production seam not added here).
        await settle(.milliseconds(50))
        #expect(await ask(queue, "c", "K1").value() == "c→K1#2")
        #expect(await ask(queue, "d", "K1").value() == "d→K1#2")
        #expect(world.made == ["K1#1", "K1#2"])
        #expect(world.calls == ["a@K1#1", "b@K1#2", "c@K1#2", "d@K1#2"])
        #expect(sleeper.durations.allSatisfy { $0 == .seconds(60) })
    }

    @Test("after finish a new call gets unavailable at once; jobs already queued are still served")
    func finish() async throws {
        world.script("a", .hold)
        let queue = makeQueue()
        var started = world.started.makeAsyncIterator()

        let a = start(queue, "a", "K1")
        #expect(await started.next() == "a")
        let b = start(queue, "b", "K2")
        await waitUntil { queue.queuedCount == 1 }
        queue.finish()

        #expect(await ask(queue, "c", "K1").error() is SystemTranslationUnavailableError)

        world.release("a", with: .success("A"))
        #expect(await settled(a).value() == "A")
        #expect(await settled(b).value() == "b→K2#2")
        #expect(world.calls == ["a@K1#1", "b@K2#2"])
    }

    @Test("jobs run at user-initiated priority, also on the task that replaces a stuck one")
    func priority() async {
        world.script("a", .hold)
        let queue = makeQueue()
        var started = world.started.makeAsyncIterator()
        var sleeps = sleeper.sleepsBegun.makeAsyncIterator()

        let a = start(queue, "a", "K1", priority: .low)
        #expect(await started.next() == "a")
        _ = await sleeps.next()
        sleeper.fireAll()
        _ = await settled(a)
        _ = await settled(start(queue, "b", "K1", priority: .low))

        #expect(world.priorities == [.userInitiated, .userInitiated])
        world.release("a", with: .success("late"))
    }
}

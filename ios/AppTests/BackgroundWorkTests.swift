import Foundation
import MirrolitCore
import MirrolitCoreTestSupport
import Synchronization
import Testing
import UIKit
@testable import Mirrolit

/// `ApplicationBackgroundWork` against a host that plays the system: the background task is begun
/// before the body and ended exactly once on every path.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct BackgroundWorkTests {
    /// A body that waits until it is cancelled, then throws `CancellationError`.
    final class Waiter: Sendable {
        private let started = Mutex(false)
        var hasStarted: Bool { started.withLock { $0 } }

        func body() async throws -> Int {
            started.withLock { $0 = true }
            await AsyncGate().wait()  // never opened: returns when the task is cancelled
            throw CancellationError()
        }
    }

    @Test("the background task is begun before the body starts")
    func beginsBeforeTheBody() async throws {
        let log = EventLog()
        let host = FakeHost(log: log)
        let work = ApplicationBackgroundWork(host: { host })
        let run = Task.detached { try await work.run("pack") { log.add("body"); return 1 } }
        // Holds the main actor, where the task is begun: a body started before the begin would run
        // (and log) meanwhile. No signal: the order is between the main actor and a detached body; a
        // blocking hold (not `settle`, which would free the main actor) is what lets a wrong order show;
        // no seam can order a body against a begin it must not precede.
        usleep(300_000)
        #expect(try await run.value == 1)
        #expect(log.all == ["begin pack", "body"])
    }

    @Test("success: the body's value, one task begun under the name and ended once")
    func success() async throws {
        let host = FakeHost()
        let work = ApplicationBackgroundWork(host: { host })
        let value = try await work.run("pack") { 42 }
        #expect(value == 42)
        #expect(host.begun.map(\.name) == ["pack"])
        #expect(host.ended == [UIBackgroundTaskIdentifier(rawValue: 1)])
    }

    @Test("a throwing body: the error reaches the caller, the task is ended once")
    func failure() async throws {
        let host = FakeHost()
        let work = ApplicationBackgroundWork(host: { host })
        await #expect(throws: FakeFailure("cut")) {
            try await work.run("pack") { () async throws -> Int in throw FakeFailure("cut") }
        }
        #expect(host.ended == [UIBackgroundTaskIdentifier(rawValue: 1)])
    }

    @Test("the caller cancelled: the body is cancelled, the task is ended once")
    func callerCancels() async throws {
        let host = FakeHost()
        let work = ApplicationBackgroundWork(host: { host })
        let waiter = Waiter()
        let caller = Task { try await work.run("pack") { try await waiter.body() } }
        await eventually { waiter.hasStarted }
        caller.cancel()
        await #expect(throws: CancellationError.self) { try await caller.value }
        #expect(host.ended == [UIBackgroundTaskIdentifier(rawValue: 1)])
    }

    @Test("the system's time runs out: the body is cancelled, the task ended in the handler, once, and the caller hears the cut")
    func expiration() async throws {
        let host = FakeHost()
        let work = ApplicationBackgroundWork(host: { host })
        let waiter = Waiter()
        let caller = Task { try await work.run("pack") { try await waiter.body() } }
        await eventually { waiter.hasStarted && host.expirations.count == 1 }
        host.expirations[0]()
        #expect(host.ended == [UIBackgroundTaskIdentifier(rawValue: 1)], "ended before the handler returns")
        await #expect(throws: BackgroundWorkCutError()) { try await caller.value }
        #expect(host.ended == [UIBackgroundTaskIdentifier(rawValue: 1)])
    }

    @Test("the caller cancelled and the system's time ran out too: the caller's cancel, never a cut")
    func callerCancelsAndExpiry() async throws {
        let host = FakeHost()
        let work = ApplicationBackgroundWork(host: { host })
        let waiter = Waiter()
        let caller = Task { try await work.run("pack") { try await waiter.body() } }
        await eventually { waiter.hasStarted && host.expirations.count == 1 }
        caller.cancel()
        host.expirations[0]()
        await #expect(throws: CancellationError.self) { try await caller.value }
        #expect(host.ended == [UIBackgroundTaskIdentifier(rawValue: 1)])
    }

    @Test("a body that finishes its work although the time ran out: its value, not a cut")
    func finishedDespiteExpiry() async throws {
        let host = FakeHost()
        let work = ApplicationBackgroundWork(host: { host })
        let expired = AsyncGate()
        let caller = Task { try await work.run("pack") { await expired.wait(); return 5 } }
        await eventually { host.expirations.count == 1 }
        host.expirations[0]()
        expired.open()
        #expect(try await caller.value == 5)
    }

    @Test("a body that fails with its own error although the time ran out: that error, not a cut")
    func ownErrorDespiteExpiry() async throws {
        let host = FakeHost()
        let work = ApplicationBackgroundWork(host: { host })
        let expired = AsyncGate()
        let caller = Task {
            try await work.run("pack") { () async throws -> Int in
                await expired.wait()
                throw FakeFailure("disk full")
            }
        }
        await eventually { host.expirations.count == 1 }
        host.expirations[0]()
        expired.open()
        await #expect(throws: FakeFailure("disk full")) { try await caller.value }
        #expect(host.ended == [UIBackgroundTaskIdentifier(rawValue: 1)])
    }

    @Test("no background time granted: the body still runs and nothing is ended")
    func notGranted() async throws {
        let host = FakeHost()
        host.granted = false
        let work = ApplicationBackgroundWork(host: { host })
        #expect(try await work.run("pack") { 7 } == 7)
        #expect(host.ended.isEmpty)
    }
}

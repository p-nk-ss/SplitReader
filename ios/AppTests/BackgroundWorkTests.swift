import Foundation
import Synchronization
import Testing
import UIKit
@testable import Mirrolit

/// `ApplicationBackgroundWork` against a host that plays the system: the background task is begun
/// before the body and ended exactly once on every path.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct BackgroundWorkTests {
    /// Grants task ids 1, 2, …; keeps each expiration handler so the test can fire it.
    final class FakeHost: BackgroundTaskHost {
        var granted = true
        var begun: [(name: String?, id: UIBackgroundTaskIdentifier)] = []
        var ended: [UIBackgroundTaskIdentifier] = []
        var expirations: [@MainActor @Sendable () -> Void] = []

        func beginBackgroundTask(
            withName taskName: String?, expirationHandler handler: (@MainActor @Sendable () -> Void)?
        ) -> UIBackgroundTaskIdentifier {
            guard granted else { return .invalid }
            let id = UIBackgroundTaskIdentifier(rawValue: begun.count + 1)
            begun.append((taskName, id))
            if let handler { expirations.append(handler) }
            return id
        }

        func endBackgroundTask(_ identifier: UIBackgroundTaskIdentifier) {
            ended.append(identifier)
        }
    }

    /// A body that waits until it is cancelled, then throws `CancellationError`.
    final class Waiter: Sendable {
        private let started = Mutex(false)
        var hasStarted: Bool { started.withLock { $0 } }

        func body() async throws -> Int {
            started.withLock { $0 = true }
            while true {
                try Task.checkCancellation()
                try await Task.sleep(for: .milliseconds(5))
            }
        }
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

    @Test("the system's time runs out: the body is cancelled and the task ended in the handler, once")
    func expiration() async throws {
        let host = FakeHost()
        let work = ApplicationBackgroundWork(host: { host })
        let waiter = Waiter()
        let caller = Task { try await work.run("pack") { try await waiter.body() } }
        await eventually { waiter.hasStarted && host.expirations.count == 1 }
        host.expirations[0]()
        #expect(host.ended == [UIBackgroundTaskIdentifier(rawValue: 1)], "ended before the handler returns")
        await #expect(throws: CancellationError.self) { try await caller.value }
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

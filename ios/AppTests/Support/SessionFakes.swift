import Foundation
import MirrolitCore
import MirrolitCoreTestSupport
@testable import Mirrolit

/// A settable epoch-ms clock shared by the tracker and the use case in tests. With `stepPerRead`, every
/// read moves it on by that much after returning (a clock that is read later reads later).
final class ManualMillis: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int64
    private var step: Int64 = 0

    var now: Int64 {
        get {
            lock.withLock {
                defer { value += step }
                return value
            }
        }
        set { lock.withLock { value = newValue } }
    }

    var stepPerRead: Int64 {
        get { lock.withLock { step } }
        set { lock.withLock { step = newValue } }
    }

    init(_ now: Int64) { value = now }
}

/// Background work whose `run` throws `BackgroundWorkCutError` before the body runs: the system's
/// expiry cutting the write, as `ApplicationBackgroundWork` reports it.
struct ExpiringBackgroundWork: BackgroundWork {
    func run<T: Sendable>(_ name: String, _ body: @escaping @Sendable () async throws -> T) async throws -> T {
        throw BackgroundWorkCutError()
    }
}

/// Background work that logs "begin <name>" and waits at `gate` before it runs the body (the system's
/// background task begun late, as when the main actor is busy).
struct GatedBackgroundWork: BackgroundWork {
    let gate: Gate
    let log: EventLog

    func run<T: Sendable>(_ name: String, _ body: @escaping @Sendable () async throws -> T) async throws -> T {
        log.add("begin \(name)")
        await gate.wait()
        let value = try await body()
        log.add("end \(name)")
        return value
    }
}

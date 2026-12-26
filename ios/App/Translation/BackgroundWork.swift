import MirrolitCore
import Synchronization
import UIKit

/// Work that should survive a short trip to the background ("Differs from Android" 5): an Offline
/// HQ pack download, or a catalog book's download (`BackgroundCatalogRepository`). `body` runs once;
/// its result or error is the caller's. When the system's time runs out the body's task is
/// cancelled and `run` throws `BackgroundWorkCutError` (MirrolitCore) — the work reports the cut
/// itself, so no caller guesses one from a `CancellationError`. The caller's own cancel stays
/// `CancellationError` (the body's error, rethrown), also when the expiry fired too. A pack
/// download the system cut keeps its `.part` and resumes when it is asked again; a catalog download
/// leaves no file.
protocol BackgroundWork: Sendable {
    func run<T: Sendable>(_ name: String, _ body: @escaping @Sendable () async throws -> T) async throws -> T
}

/// The app's side of a background task (`UIApplication`), so tests can play the system.
@MainActor
protocol BackgroundTaskHost: AnyObject {
    func beginBackgroundTask(
        withName taskName: String?, expirationHandler handler: (@MainActor @Sendable () -> Void)?
    ) -> UIBackgroundTaskIdentifier
    func endBackgroundTask(_ identifier: UIBackgroundTaskIdentifier)
}

extension UIApplication: BackgroundTaskHost {}

/// `BackgroundWork` over `beginBackgroundTask` / `endBackgroundTask`. The background task is ended
/// exactly once on every path: the body succeeding, throwing, being cancelled by its caller, or
/// the system's expiration (which cancels the body and ends the task before the handler returns,
/// as the system requires). The task is begun before the body starts. When the system grants no
/// background task the body still runs.
///
/// What the caller gets: the body's value when it returned one (even after an expiry: the work was
/// done). When the body threw: the body's error (a `CancellationError`) if the caller was cancelled,
/// the expiry or not; else `BackgroundWorkCutError` if the expiry fired and the body threw a
/// `CancellationError` (the cancel the expiry caused; the transports and the pack store turn a
/// cancelled call into one); else the body's error (a real failure after the expiry stays itself).
struct ApplicationBackgroundWork: BackgroundWork {
    private let host: @MainActor @Sendable () -> any BackgroundTaskHost

    init(host: @escaping @MainActor @Sendable () -> any BackgroundTaskHost = { UIApplication.shared }) {
        self.host = host
    }

    func run<T: Sendable>(_ name: String, _ body: @escaping @Sendable () async throws -> T) async throws -> T {
        let expiry = Expiry()
        let task = await BackgroundTask.begin(name, host: host, onExpiry: { expiry.fire() })
        let work = Task { try await body() }
        expiry.link { work.cancel() }
        do {
            let value = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
            await task.end()
            return value
        } catch {
            await task.end()
            // Only the cancellation the expiry caused is the cut: any other error is the body's own.
            if !Task.isCancelled, expiry.hasFired, error is CancellationError { throw BackgroundWorkCutError() }
            throw error
        }
    }
}

/// The expiration handler's way to the body's task, which starts after the background task is
/// begun: an expiry before the link cancels the task as soon as it is linked.
private final class Expiry: Sendable {
    private struct State {
        var fired = false
        var cancel: (@Sendable () -> Void)?
    }

    private let state = Mutex(State())

    /// The system's expiration has fired.
    var hasFired: Bool { state.withLock { $0.fired } }

    func fire() {
        let cancel = state.withLock { state -> (@Sendable () -> Void)? in
            state.fired = true
            return state.cancel
        }
        cancel?()
    }

    func link(_ cancel: @escaping @Sendable () -> Void) {
        let fired = state.withLock { state -> Bool in
            state.cancel = cancel
            return state.fired
        }
        if fired { cancel() }
    }
}

/// One background task, ended at most once.
@MainActor
private final class BackgroundTask {
    private let host: any BackgroundTaskHost
    private var identifier = UIBackgroundTaskIdentifier.invalid

    private init(host: any BackgroundTaskHost) {
        self.host = host
    }

    static func begin(
        _ name: String, host: @MainActor () -> any BackgroundTaskHost, onExpiry: @escaping @Sendable () -> Void
    ) -> BackgroundTask {
        let host = host()
        let task = BackgroundTask(host: host)
        task.identifier = host.beginBackgroundTask(withName: name) { [weak task] in
            onExpiry()
            task?.end()
        }
        return task
    }

    /// Ends the task; later calls do nothing.
    func end() {
        guard identifier != .invalid else { return }
        let ending = identifier
        identifier = .invalid
        host.endBackgroundTask(ending)
    }
}

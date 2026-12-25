import Foundation
import UIKit

/// Where the app is: in front and taking touches, in front but not taking them (Control Centre, a
/// banner pulled down, on the way to or back from the background), or in the background.
enum AppPhase: Equatable {
    case active
    case inactive
    case background
}

/// A change of the app's activity, in UIKit's order.
enum AppActivityEvent: Equatable {
    /// Will resign active (the way down starts; also Control Centre).
    case resignedActive
    /// Did enter the background.
    case enteredBackground
    /// Did become active.
    case becameActive
    /// Will terminate (the app switcher's swipe while the app still runs): the process ends when the
    /// delivery returns.
    case terminating
}

/// The app's activity from one source (the reader's sessions, its translation and its list's flush
/// hear it here). Every event is delivered synchronously, on the main actor, inside the system's own
/// notification: work done in a handler is done before the system goes on (did-enter-background
/// ends the session inside the call, will-terminate waits for the writes inside it). The app does
/// not support multiple windows, so the app's activity is the scene's.
@MainActor
protocol AppActivity: AnyObject {
    /// The phase now (as of the last event).
    var phase: AppPhase { get }
    /// Calls `handler` with every event until the returned observation is cancelled or released.
    func observe(_ handler: @escaping @MainActor (AppActivityEvent) -> Void) -> AppActivityObservation
}

/// One `AppActivity.observe` registration: ends on `cancel()` or when released.
@MainActor
final class AppActivityObservation {
    private var onCancel: (@MainActor () -> Void)?

    init(onCancel: @escaping @MainActor () -> Void) {
        self.onCancel = onCancel
    }

    func cancel() {
        let onCancel = onCancel
        self.onCancel = nil
        onCancel?()
    }

    isolated deinit { cancel() }
}

/// `AppActivity` from UIKit's application notifications, heard with `queue: nil`: UIKit posts them on
/// the main thread, so each handler runs inside the post. Will-enter-foreground only moves the phase
/// to inactive (the way back; nothing hears it). Built once, by `AppContainer`.
@MainActor
final class UIKitAppActivity: AppActivity {
    private(set) var phase: AppPhase
    private let notifications: NotificationCenter
    private var observers: [any NSObjectProtocol] = []
    /// In registration order: every event reaches the handlers in the order they were registered.
    private var handlers: [(id: UUID, handler: @MainActor (AppActivityEvent) -> Void)] = []

    /// `notifications`: where UIKit's notifications are heard (tests give their own). `phase`: the
    /// phase at start; nil reads `UIApplication.shared.applicationState`.
    init(notifications: NotificationCenter = .default, phase: AppPhase? = nil) {
        self.notifications = notifications
        // Only a starting value (the container is built before the scene is active): the first
        // notification corrects it.
        self.phase = phase ?? Self.phase(of: UIApplication.shared.applicationState)
        let events: [(Notification.Name, AppActivityEvent)] = [
            (UIApplication.willResignActiveNotification, .resignedActive),
            (UIApplication.didEnterBackgroundNotification, .enteredBackground),
            (UIApplication.didBecomeActiveNotification, .becameActive),
            (UIApplication.willTerminateNotification, .terminating),
        ]
        observers = events.map { name, event in
            notifications.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.deliver(event) }
            }
        }
        observers.append(notifications.addObserver(
            forName: UIApplication.willEnterForegroundNotification, object: nil, queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.phase = .inactive }
        })
    }

    isolated deinit {
        observers.forEach { notifications.removeObserver($0) }
    }

    func observe(_ handler: @escaping @MainActor (AppActivityEvent) -> Void) -> AppActivityObservation {
        let id = UUID()
        handlers.append((id, handler))
        return AppActivityObservation { [weak self] in self?.handlers.removeAll { $0.id == id } }
    }

    private func deliver(_ event: AppActivityEvent) {
        phase = Self.phase(after: event)
        for (_, handler) in handlers { handler(event) }
    }

    /// The phase an event leaves the app in.
    nonisolated static func phase(after event: AppActivityEvent) -> AppPhase {
        switch event {
        case .resignedActive: .inactive
        case .enteredBackground, .terminating: .background
        case .becameActive: .active
        }
    }

    private static func phase(of state: UIApplication.State) -> AppPhase {
        switch state {
        case .active: .active
        case .background: .background
        default: .inactive
        }
    }
}

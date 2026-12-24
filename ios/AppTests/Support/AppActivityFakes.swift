import Foundation
@testable import Mirrolit

/// An `AppActivity` the test drives: `send` moves the phase as UIKit's event would
/// (`UIKitAppActivity.phase(after:)`) and delivers the event to every observer, synchronously.
@MainActor
final class FakeAppActivity: AppActivity {
    private(set) var phase: AppPhase
    private var handlers: [UUID: @MainActor (AppActivityEvent) -> Void] = [:]

    init(phase: AppPhase = .active) {
        self.phase = phase
    }

    /// Observers registered now.
    var observerCount: Int { handlers.count }

    func observe(_ handler: @escaping @MainActor (AppActivityEvent) -> Void) -> AppActivityObservation {
        let id = UUID()
        handlers[id] = handler
        return AppActivityObservation { [weak self] in self?.handlers[id] = nil }
    }

    /// The app's activity changed: each event in turn.
    func send(_ events: AppActivityEvent...) {
        for event in events {
            phase = UIKitAppActivity.phase(after: event)
            for handler in handlers.values { handler(event) }
        }
    }
}

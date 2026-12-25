import Foundation
@testable import Mirrolit

/// An `AppActivity` the test drives: `send` moves the phase as UIKit's event would
/// (`UIKitAppActivity.phase(after:)`) and delivers the event to every observer, synchronously.
@MainActor
final class FakeAppActivity: AppActivity {
    private(set) var phase: AppPhase
    /// In registration order, as `UIKitAppActivity` delivers.
    private var handlers: [(id: UUID, handler: @MainActor (AppActivityEvent) -> Void)] = []

    init(phase: AppPhase = .active) {
        self.phase = phase
    }

    /// Observers registered now.
    var observerCount: Int { handlers.count }

    func observe(_ handler: @escaping @MainActor (AppActivityEvent) -> Void) -> AppActivityObservation {
        let id = UUID()
        handlers.append((id, handler))
        return AppActivityObservation { [weak self] in self?.handlers.removeAll { $0.id == id } }
    }

    /// The app's activity changed: each event in turn.
    func send(_ events: AppActivityEvent...) {
        for event in events {
            phase = UIKitAppActivity.phase(after: event)
            for (_, handler) in handlers { handler(event) }
        }
    }
}

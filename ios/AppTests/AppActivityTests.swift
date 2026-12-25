import Foundation
import Testing
import UIKit
@testable import Mirrolit

/// `UIKitAppActivity` over its own `NotificationCenter`: UIKit's notifications become events,
/// delivered inside the post, with the phase each leaves the app in.
@MainActor
struct AppActivityTests {
    @MainActor
    final class Heard {
        var all: [String] = []
    }

    private static func post(_ name: Notification.Name, _ center: NotificationCenter) {
        center.post(name: name, object: nil)
    }

    @Test("each of UIKit's four notifications is one event, heard inside the post, after the phase has moved; will-enter-foreground only moves the phase")
    func notificationsBecomeEvents() {
        let center = NotificationCenter()
        let activity = UIKitAppActivity(notifications: center, phase: .active)
        let heard = Heard()
        let observation = activity.observe { heard.all.append("\($0) \(activity.phase)") }

        Self.post(UIApplication.willResignActiveNotification, center)
        #expect(heard.all == ["resignedActive inactive"], "not heard inside the post, or before the phase moved")
        #expect(activity.phase == .inactive)
        Self.post(UIApplication.didEnterBackgroundNotification, center)
        #expect(activity.phase == .background)
        Self.post(UIApplication.willEnterForegroundNotification, center)
        #expect(activity.phase == .inactive)
        Self.post(UIApplication.didBecomeActiveNotification, center)
        #expect(activity.phase == .active)
        Self.post(UIApplication.willTerminateNotification, center)
        #expect(heard.all == [
            "resignedActive inactive", "enteredBackground background", "becameActive active",
            "terminating background",
        ])
        withExtendedLifetime(observation) {}
    }

    @Test("every event reaches the observers in the order they registered")
    func registrationOrder() {
        let center = NotificationCenter()
        let activity = UIKitAppActivity(notifications: center, phase: .active)
        let heard = Heard()
        let observations = (0..<12).map { i in activity.observe { _ in heard.all.append("\(i)") } }

        Self.post(UIApplication.willResignActiveNotification, center)
        #expect(heard.all == (0..<12).map { "\($0)" })
        withExtendedLifetime(observations) {}
    }

    @Test("a cancelled or released observation hears nothing more; the phase still moves")
    func observationEnds() {
        let center = NotificationCenter()
        let activity = UIKitAppActivity(notifications: center, phase: .background)
        let heard = Heard()
        let cancelled = activity.observe { heard.all.append("cancelled \($0)") }
        do {
            let released = activity.observe { heard.all.append("released \($0)") }
            withExtendedLifetime(released) {}
        }
        let kept = activity.observe { heard.all.append("kept \($0)") }

        cancelled.cancel()
        Self.post(UIApplication.didBecomeActiveNotification, center)
        #expect(heard.all == ["kept becameActive"])
        #expect(activity.phase == .active)
        withExtendedLifetime(kept) {}
    }
}

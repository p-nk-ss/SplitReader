// The one bounded poll of the three test targets. It records nothing (this library imports no
// `Testing`): each target wraps it once (Core's and the app's `eventually`, Data's `waitUntil`) to
// record an issue at the caller's line.
//
// A poll waits for something to happen. It can never show that something did NOT happen: an absence
// check follows a deterministic signal (a clock advanced, a gate opened, a pause released, a marker
// sent through the same serial path), never a poll and never a fixed pause.

/// Whether `condition` holds within `bound` of wall-clock time. The condition is checked before the
/// first wait, then again after every `interval` (the wait lets the other tasks run); it is evaluated
/// on the caller's actor (`isolation`), so a `@MainActor` test may read main-actor state in it. Only
/// a failing test ever reaches the bound. A cancelled caller gets one last check instead of the rest
/// of the bound.
public func pollUntil(
    within bound: Duration = .seconds(5),
    every interval: Duration = .milliseconds(1),
    isolation: isolated (any Actor)? = #isolation,
    _ condition: () async -> Bool
) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now + bound
    while true {
        if await condition() { return true }
        guard clock.now < deadline else { return false }
        do {
            try await Task.sleep(for: interval)
        } catch {
            return await condition()
        }
    }
}

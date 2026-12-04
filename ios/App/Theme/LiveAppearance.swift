import MirrolitCore
import Observation

/// The reading appearance as the app's views see it: one for the app, owned by `AppContainer`,
/// following `ReadingPreferences.appearanceUpdates()` (Android: `AppThemeViewModel` and the screens
/// collecting `progressManager.appearance`). Settings, the app's colour scheme and tint, and the
/// reader all read this value, so a change on one surface shows on every other.
///
/// A change made here (`update`) is the value at once — a slider being dragged reads it back on the
/// next frame — and is sent to the preferences, whose stream echoes it later. Echoes of earlier
/// steps of a drag arrive after later steps were shown; they are recognised and skipped, so the
/// value never steps back. A value the store publishes that this holder did not send (a change made
/// elsewhere, or a merge with one) is taken as it is.
@MainActor
@Observable
final class LiveAppearance {
    private(set) var value: ReadingAppearance

    var palette: ReaderPalette { ReaderPalette.of(value.theme) }

    @ObservationIgnored private let preferences: any ReadingPreferences
    /// Values set here whose echo has not come back yet, oldest first.
    @ObservationIgnored private var unechoed: [ReadingAppearance] = []
    @ObservationIgnored private var following: Task<Void, Never>?

    init(preferences: any ReadingPreferences) {
        self.preferences = preferences
        value = preferences.appearance
        following = Task { [weak self] in
            for await appearance in preferences.appearanceUpdates() {
                guard let self else { return }
                received(appearance)
            }
        }
    }

    /// Applies `transform` to the shown value at once (sanitized, as the store does) and stores it
    /// through the preferences.
    func update(_ transform: @Sendable (ReadingAppearance) -> ReadingAppearance) {
        let next = transform(value).sanitized()
        guard next != value else { return }
        value = next
        unechoed.append(next)
        preferences.updateAppearance(transform)
    }

    private func received(_ appearance: ReadingAppearance) {
        if let index = unechoed.firstIndex(of: appearance) {
            // The echo of a value set here: anything sent after it is still on its way.
            unechoed.removeFirst(index + 1)
            if !unechoed.isEmpty { return }
        } else {
            unechoed.removeAll()
        }
        if appearance != value { value = appearance }
    }

    isolated deinit { following?.cancel() }
}

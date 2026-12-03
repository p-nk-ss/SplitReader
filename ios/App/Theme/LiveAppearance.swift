import MirrolitCore
import Observation

/// The reading appearance as the app's views see it: one for the app, owned by `AppContainer`,
/// following `ReadingPreferences.appearanceUpdates()` (Android: `AppThemeViewModel` and the screens
/// collecting `progressManager.appearance`). Settings, the app's colour scheme and tint, and the
/// reader all read this value, so a change on one surface shows on every other. Changes go through
/// `ReadingPreferences.updateAppearance`, never here.
@MainActor
@Observable
final class LiveAppearance {
    private(set) var value: ReadingAppearance

    var palette: ReaderPalette { ReaderPalette.of(value.theme) }

    @ObservationIgnored private var following: Task<Void, Never>?

    init(preferences: any ReadingPreferences) {
        value = preferences.appearance
        following = Task { [weak self] in
            for await appearance in preferences.appearanceUpdates() {
                guard let self else { return }
                if appearance != value { value = appearance }
            }
        }
    }

    isolated deinit { following?.cancel() }
}

import Foundation
import MirrolitCore
import Observation

/// The Library's reading summary (HomeViewModel.kt `statsFlow`): the line "N minutes of reading this
/// week · M words saved.", the streak ribbon and "+N MIN TODAY". One for the app's life; it follows its
/// streams only while the Library shows (`follow`).
///
/// It follows the sessions of the last `horizonDays` days and every saved word, keeps the last list of
/// each, and computes `summary` from them in Core (`LibrarySummary.make`) with the clock and calendar
/// read at that moment: on every list, at `follow`'s start and when the app becomes active
/// (`AppActivity`'s became-active, heard for the model's life), so a Library left open over midnight
/// gets the new "today" (Differs 10).
/// `follow` is `ReadingStatsFollower`'s, shared with the Almanac (one caller).
@MainActor
@Observable
final class LibrarySummaryModel {
    /// The sessions followed reach back this far: the streak's window.
    static let horizonDays = ReadingStats.streakDays

    private(set) var summary: LibrarySummary = .empty
    /// Both streams have delivered once: until then `summary` is a placeholder the screen does not show (no
    /// empty state flashes before the first lists of a reader with data), however long that takes.
    private(set) var hasLoaded = false

    @ObservationIgnored private let now: () -> Int64
    /// The calendar days are counted in (the device's current one, its time zone included).
    @ObservationIgnored private let calendar: () -> Calendar
    /// The two streams and their last lists (`ReadingStatsFollower`: one caller).
    @ObservationIgnored private let streams: ReadingStatsFollower
    /// The app's activity heard for the model's life: became-active refreshes.
    @ObservationIgnored private var activityObservation: AppActivityObservation?

    /// `appActivity`: the container's one; every became-active (a return from the background or from
    /// inactive) refreshes `summary` from the clock.
    init(
        sessions: any ReadingSessionRepository, words: any SavedWordRepository, now: @escaping () -> Int64,
        calendar: @escaping () -> Calendar = { .current }, appActivity: any AppActivity
    ) {
        self.now = now
        self.calendar = calendar
        streams = ReadingStatsFollower(
            sessions: sessions, words: words, horizonDays: Self.horizonDays, now: now, calendar: calendar)
        activityObservation = appActivity.observe { [weak self] event in
            if event == .becameActive { self?.refresh() }
        }
    }

    /// Follows observeSessions(since: ReadingStats.since(daysBack: horizonDays, now: now(), calendar:
    /// calendar()).queryBound) and
    /// observeAll() until the calling task is cancelled, refreshing on each value. Neither stream ends by
    /// itself (a failed read is observed again in Data, the last value stays meanwhile). A list taken
    /// after the calling task was cancelled is dropped. Every stream it made has ended when it returns. A second call while one runs waits until
    /// that one ends (or its own task is cancelled), then follows.
    func follow() async {
        await streams.follow { [weak self] in self?.refresh() }
    }

    /// `summary` = LibrarySummary.make(sessions, words, now(), calendar()) from the last values.
    func refresh() {
        hasLoaded = streams.hasLoaded
        summary = LibrarySummary.make(sessions: streams.sessions, words: streams.words, now: now(), calendar: calendar())
    }
}

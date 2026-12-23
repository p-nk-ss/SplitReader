import Foundation
import MirrolitCore
import Observation

/// The Library's reading summary (HomeViewModel.kt `statsFlow`): the line "N minutes of reading this
/// week · M words saved.", the streak ribbon and "+N MIN TODAY". One for the app's life; it follows its
/// streams only while the Library shows (`follow`).
///
/// It follows the sessions of the last `horizonDays` days and every saved word, keeps the last list of
/// each, and computes `summary` from them in Core (`LibrarySummary.make`) with the clock and calendar
/// read at that moment: on every list, at `follow`'s start and when the screen asks (`refresh`, on the
/// scene becoming active), so a Library left open over midnight gets the new "today" (Differs 10).
/// `follow` is `ReadingStatsFollower`'s, shared with the Almanac (a stream that ends by itself, one caller).
@MainActor
@Observable
final class LibrarySummaryModel {
    /// How long `follow` waits before it observes again a stream that ended by itself.
    nonisolated static let restartDelay: Duration = .seconds(2)
    /// The sessions followed reach back this far: the streak's window.
    static let horizonDays = ReadingStats.streakDays

    private(set) var summary: LibrarySummary = .empty
    /// Both streams have delivered once: until then `summary` is a placeholder the screen does not show (no
    /// empty state flashes before the first lists of a reader with data).
    private(set) var hasLoaded = false

    @ObservationIgnored private let now: () -> Int64
    /// The calendar days are counted in (the device's current one, its time zone included).
    @ObservationIgnored private let calendar: () -> Calendar
    /// The two streams and their last lists (`ReadingStatsFollower`: the Words rules, one caller).
    @ObservationIgnored private let streams: ReadingStatsFollower

    init(
        sessions: any ReadingSessionRepository, words: any SavedWordRepository, now: @escaping () -> Int64,
        calendar: @escaping () -> Calendar = { .current },
        restartPause: @escaping () async -> Void = { try? await Task.sleep(for: LibrarySummaryModel.restartDelay) }
    ) {
        self.now = now
        self.calendar = calendar
        streams = ReadingStatsFollower(
            sessions: sessions, words: words, horizonDays: Self.horizonDays, now: now, calendar: calendar,
            restartPause: restartPause)
    }

    /// Follows observeSessions(since: ReadingStats.since(daysBack: horizonDays, now: now(), calendar:
    /// calendar()).queryBound) and
    /// observeAll() until the calling task is cancelled, refreshing on each value. A stream that ends by
    /// itself keeps its last value and, after `restartPause`, is made again (`since` recomputed); a
    /// cancellation during the pause ends it. A list taken after the calling task was cancelled is
    /// dropped. Every stream it made has ended when it returns. A second call while one runs waits until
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

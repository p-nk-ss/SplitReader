import Foundation
import MirrolitCore
import Observation

/// The Almanac tab's figures (AlmanacViewModel.kt). One for the app's life; it follows its streams
/// only while the screen shows (`follow`).
///
/// It follows two streams, the sessions of the last `horizonDays` days and every saved word, and keeps
/// the last list of each; `figures` is computed from them in Core (`AlmanacFigures.make`) with the
/// clock and calendar read at that moment, on every list, on a `range` change, at `follow`'s start and
/// when the screen asks (`refresh`, on the scene becoming active): an Almanac left open over midnight
/// gets the new "today" (Differs 10). A range change makes no new stream: the sessions stream reaches
/// back as far as the longest range.
@MainActor
@Observable
final class AlmanacViewModel {
    /// How long `follow` waits before it observes again a stream that ended by itself (as WordsViewModel's
    /// first pause).
    nonisolated static let restartDelay: Duration = .seconds(2)
    /// The sessions followed reach back this far: the longest range (All time).
    static let horizonDays = TimeRange.all.daysBack

    var range: TimeRange = .week {
        didSet { refresh() }
    }
    private(set) var figures: AlmanacFigures = .empty(.week)
    /// Both streams have delivered once: until then `figures` is a placeholder the screen does not show (no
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
        restartPause: @escaping () async -> Void = { try? await Task.sleep(for: AlmanacViewModel.restartDelay) }
    ) {
        self.now = now
        self.calendar = calendar
        streams = ReadingStatsFollower(
            sessions: sessions, words: words, horizonDays: Self.horizonDays, now: now, calendar: calendar,
            restartPause: restartPause)
    }

    /// Follows observeSessions(since: ReadingStats.since(daysBack: horizonDays, now: now(), calendar:
    /// calendar()).queryBound) and
    /// observeAll() until the calling task is cancelled, refreshing on each value. Each stream is
    /// followed in its own child task; one that ends by itself (a database read failure) keeps its last
    /// value and, after `restartPause`, is made again (`since` recomputed) — never at once; a
    /// cancellation during the pause ends it (the user's answer of 2026-12-19, as Words). A list taken
    /// after the calling task was cancelled is dropped. Every stream it made has ended when it returns.
    /// A second call while one runs waits until that one ends (or its own task is cancelled), then
    /// follows: the screen's `.task` is the one caller, and re-entering the tab can start the next call
    /// before the cancelled one has left.
    func follow() async {
        await streams.follow { [weak self] in self?.refresh() }
    }

    /// `figures` = AlmanacFigures.make(sessions, words, range, now(), calendar()) from the last values.
    func refresh() {
        hasLoaded = streams.hasLoaded
        figures = AlmanacFigures.make(
            sessions: streams.sessions, words: streams.words, range: range, now: now(), calendar: calendar())
    }
}

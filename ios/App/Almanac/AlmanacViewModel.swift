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

    @ObservationIgnored private let sessionRepository: any ReadingSessionRepository
    @ObservationIgnored private let wordRepository: any SavedWordRepository
    @ObservationIgnored private let now: () -> Int64
    /// The calendar days are counted in (the device's current one, its time zone included).
    @ObservationIgnored private let calendar: () -> Calendar
    /// Waits before a stream that ended by itself is observed again; returns early when the calling
    /// task is cancelled (the app sleeps `restartDelay`; tests pass a gate).
    @ObservationIgnored private let restartPause: () async -> Void
    /// The last lists the streams delivered (kept when a stream ends, and between follows).
    @ObservationIgnored private var sessions: [ReadingSession] = []
    @ObservationIgnored private var words: [SavedWord] = []
    /// `follow` is running.
    @ObservationIgnored private var following = false
    /// The calls of `follow` waiting for the running one to end.
    @ObservationIgnored private var followWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]

    init(
        sessions: any ReadingSessionRepository, words: any SavedWordRepository, now: @escaping () -> Int64,
        calendar: @escaping () -> Calendar = { .current },
        restartPause: @escaping () async -> Void = { try? await Task.sleep(for: AlmanacViewModel.restartDelay) }
    ) {
        sessionRepository = sessions
        wordRepository = words
        self.now = now
        self.calendar = calendar
        self.restartPause = restartPause
    }

    /// Follows observeSessions(since: ReadingStats.since(daysBack: horizonDays, now: now())) and
    /// observeAll() until the calling task is cancelled, refreshing on each value. Each stream is
    /// followed in its own child task; one that ends by itself (a database read failure) keeps its last
    /// value and, after `restartPause`, is made again (`since` recomputed) — never at once; a
    /// cancellation during the pause ends it (the user's answer of 2026-12-19, as Words). A list taken
    /// after the calling task was cancelled is dropped. Every stream it made has ended when it returns.
    /// A second call while one runs waits until that one ends (or its own task is cancelled), then
    /// follows: the screen's `.task` is the one caller, and re-entering the tab can start the next call
    /// before the cancelled one has left.
    func follow() async {
        while following {
            guard !Task.isCancelled else { return }
            await followEnded()
        }
        guard !Task.isCancelled else { return }
        following = true
        refresh()
        await withDiscardingTaskGroup { group in
            group.addTask { await self.followSessions() }
            group.addTask { await self.followWords() }
        }
        following = false
        let waiting = followWaiters.values
        followWaiters = [:]
        for waiter in waiting { waiter.resume() }
    }

    /// `figures` = AlmanacFigures.make(sessions, words, range, now(), calendar()) from the last values.
    func refresh() {
        figures = AlmanacFigures.make(sessions: sessions, words: words, range: range, now: now(), calendar: calendar())
    }

    private func followSessions() async {
        while !Task.isCancelled {
            let since = ReadingStats.since(daysBack: Self.horizonDays, now: now())
            for await list in sessionRepository.observeSessions(since: since) {
                guard !Task.isCancelled else { return }
                sessions = list
                refresh()
            }
            guard !Task.isCancelled else { return }
            await restartPause()
        }
    }

    private func followWords() async {
        while !Task.isCancelled {
            for await list in wordRepository.observeAll() {
                guard !Task.isCancelled else { return }
                words = list
                refresh()
            }
            guard !Task.isCancelled else { return }
            await restartPause()
        }
    }

    /// Returns when the running `follow` ends, or at once when the calling task is (or gets) cancelled.
    private func followEnded() async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                if Task.isCancelled { continuation.resume() } else { followWaiters[id] = continuation }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.followWaiters.removeValue(forKey: id)?.resume() }
        }
    }
}

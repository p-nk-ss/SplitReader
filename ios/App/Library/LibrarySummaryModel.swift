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
/// `follow` keeps AlmanacViewModel.follow's rules (a stream that ends by itself, one caller).
@MainActor
@Observable
final class LibrarySummaryModel {
    /// How long `follow` waits before it observes again a stream that ended by itself.
    nonisolated static let restartDelay: Duration = .seconds(2)
    /// The sessions followed reach back this far: the streak's window.
    static let horizonDays = ReadingStats.streakDays

    private(set) var summary: LibrarySummary = .empty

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
        restartPause: @escaping () async -> Void = { try? await Task.sleep(for: LibrarySummaryModel.restartDelay) }
    ) {
        sessionRepository = sessions
        wordRepository = words
        self.now = now
        self.calendar = calendar
        self.restartPause = restartPause
    }

    /// Follows observeSessions(since: ReadingStats.since(daysBack: horizonDays, now: now())) and
    /// observeAll() until the calling task is cancelled, refreshing on each value. A stream that ends by
    /// itself keeps its last value and, after `restartPause`, is made again (`since` recomputed); a
    /// cancellation during the pause ends it. A list taken after the calling task was cancelled is
    /// dropped. Every stream it made has ended when it returns. A second call while one runs waits until
    /// that one ends (or its own task is cancelled), then follows.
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

    /// `summary` = LibrarySummary.make(sessions, words, now(), calendar()) from the last values.
    func refresh() {
        summary = LibrarySummary.make(sessions: sessions, words: words, now: now(), calendar: calendar())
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

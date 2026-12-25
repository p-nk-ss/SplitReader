import Foundation
import MirrolitCore

/// The two streams under the reading figures — the sessions of the last `horizonDays` days and every
/// saved word — followed for one screen's view model (`AlmanacViewModel`, `LibrarySummaryModel`). It keeps
/// the last list of each, also between follows.
///
/// `follow(onChange:)` follows each stream in its own child task (`since` computed from `now()` and
/// `calendar()` when the follow starts). The streams never end by themselves: a failed read is observed
/// again in Data, and the last list stays meanwhile. A list taken after the calling task was cancelled
/// is dropped. Every stream it made has ended when it returns. A second call while one runs waits until
/// that one ends (or its own task is cancelled), then follows: the screen's `.task` is the one caller,
/// and re-entering the tab can start the next call before the cancelled one has left.
@MainActor
final class ReadingStatsFollower {
    private(set) var sessions: [ReadingSession] = []
    private(set) var words: [SavedWord] = []
    /// Both streams have delivered a list at least once (in this or an earlier follow): until then the
    /// lists are not known, not empty — a stream that has not answered yet (a database still opening,
    /// or one whose reads fail) keeps the figures loading (the user's answer of 2026-12-25).
    var hasLoaded: Bool { sessionsArrived && wordsArrived }
    private var sessionsArrived = false
    private var wordsArrived = false

    private let sessionRepository: any ReadingSessionRepository
    private let wordRepository: any SavedWordRepository
    private let horizonDays: Int
    private let now: () -> Int64
    /// The calendar the window's days are counted in.
    private let calendar: () -> Calendar
    /// `follow` is running.
    private var following = false
    /// The calls of `follow` waiting for the running one to end.
    private var followWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]

    init(
        sessions: any ReadingSessionRepository, words: any SavedWordRepository, horizonDays: Int,
        now: @escaping () -> Int64, calendar: @escaping () -> Calendar
    ) {
        sessionRepository = sessions
        wordRepository = words
        self.horizonDays = horizonDays
        self.now = now
        self.calendar = calendar
    }

    /// Follows both streams until the calling task is cancelled; `onChange` runs once at the start (after
    /// any wait for a running call) and on every list taken.
    func follow(onChange: @escaping @MainActor () -> Void) async {
        while following {
            guard !Task.isCancelled else { return }
            await followEnded()
        }
        guard !Task.isCancelled else { return }
        following = true
        onChange()
        await withDiscardingTaskGroup { group in
            group.addTask { await self.followSessions(onChange) }
            group.addTask { await self.followWords(onChange) }
        }
        following = false
        let waiting = followWaiters.values
        followWaiters = [:]
        for waiter in waiting { waiter.resume() }
    }

    private func followSessions(_ onChange: @MainActor () -> Void) async {
        let since = ReadingStats.since(daysBack: horizonDays, now: now(), calendar: calendar())
        for await list in sessionRepository.observeSessions(since: since.queryBound) {
            guard !Task.isCancelled else { return }
            sessions = list
            sessionsArrived = true
            onChange()
        }
    }

    private func followWords(_ onChange: @MainActor () -> Void) async {
        for await list in wordRepository.observeAll() {
            guard !Task.isCancelled else { return }
            words = list
            wordsArrived = true
            onChange()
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

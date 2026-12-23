import Foundation
import MirrolitCore

/// The two streams under the reading figures — the sessions of the last `horizonDays` days and every
/// saved word — followed for one screen's view model (`AlmanacViewModel`, `LibrarySummaryModel`). It keeps
/// the last list of each, also when a stream ends and between follows.
///
/// `follow(onChange:)` is the Words rules: each stream in its own child task; one that ends by itself
/// keeps its last value (an empty list when it had none: arrived) and, after `restartPause`, is made
/// again (`since` recomputed from `now()` and `calendar()`) — never at once; a cancellation during the
/// pause ends it. A list taken after the calling task was
/// cancelled is dropped. Every stream it made has ended when it returns. A second call while one runs
/// waits until that one ends (or its own task is cancelled), then follows: the screen's `.task` is the
/// one caller, and re-entering the tab can start the next call before the cancelled one has left.
@MainActor
final class ReadingStatsFollower {
    private(set) var sessions: [ReadingSession] = []
    private(set) var words: [SavedWord] = []
    /// Both streams have delivered a list at least once (in this or an earlier follow), or ended by
    /// themselves before their first one (a read failure: that part counts as empty, so the other's
    /// figures show; the user's answer of 2026-12-23): until then the lists are not known, not empty —
    /// a stream that has not answered yet shows nothing.
    var hasLoaded: Bool { sessionsArrived && wordsArrived }
    private var sessionsArrived = false
    private var wordsArrived = false

    private let sessionRepository: any ReadingSessionRepository
    private let wordRepository: any SavedWordRepository
    private let horizonDays: Int
    private let now: () -> Int64
    /// The calendar the window's days are counted in.
    private let calendar: () -> Calendar
    /// Waits before a stream that ended by itself is observed again; returns early when the calling
    /// task is cancelled.
    private let restartPause: () async -> Void
    /// `follow` is running.
    private var following = false
    /// The calls of `follow` waiting for the running one to end.
    private var followWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]

    init(
        sessions: any ReadingSessionRepository, words: any SavedWordRepository, horizonDays: Int,
        now: @escaping () -> Int64, calendar: @escaping () -> Calendar, restartPause: @escaping () async -> Void
    ) {
        sessionRepository = sessions
        wordRepository = words
        self.horizonDays = horizonDays
        self.now = now
        self.calendar = calendar
        self.restartPause = restartPause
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
        while !Task.isCancelled {
            let since = ReadingStats.since(daysBack: horizonDays, now: now(), calendar: calendar())
            for await list in sessionRepository.observeSessions(since: since.queryBound) {
                guard !Task.isCancelled else { return }
                sessions = list
                sessionsArrived = true
                onChange()
            }
            guard !Task.isCancelled else { return }
            if !sessionsArrived {
                // Ended (a read failure) before its first list: counted as arrived empty, so the other
                // stream's figures show; a later list replaces it.
                sessionsArrived = true
                onChange()
            }
            await restartPause()
        }
    }

    private func followWords(_ onChange: @MainActor () -> Void) async {
        while !Task.isCancelled {
            for await list in wordRepository.observeAll() {
                guard !Task.isCancelled else { return }
                words = list
                wordsArrived = true
                onChange()
            }
            guard !Task.isCancelled else { return }
            if !wordsArrived {
                wordsArrived = true  // as the sessions' stream above
                onChange()
            }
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

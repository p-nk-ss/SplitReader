import Foundation
import MirrolitCore
import Testing
@testable import Mirrolit

/// `LibrarySummaryModel` over `FakeReadingSessionRepository` and `FakeSavedWordRepository`
/// (HomeViewModel.kt `statsFlow`; Android has no test for it): the two streams, the clock (Differs 10)
/// and AlmanacViewModel's rules for a stream that ends by itself and for one caller (Review Focus 4).
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct LibrarySummaryModelTests {
    private static let day: Int64 = 86_400_000
    private static let hour: Int64 = 3_600_000

    private static func utc(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> Int64 {
        let date = utcCalendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
        return Int64((date.timeIntervalSince1970 * 1000).rounded())
    }

    /// 2026-12-21 12:00 UTC (the Task 3 instant).
    private static let now = utc(2026, 12, 21, 12)

    private static func session(_ id: Int64, at startedAt: Int64, seconds: Int) -> ReadingSession {
        ReadingSession(
            id: id, bookUri: "k", bookTitle: "T", sourceLang: "en", startedAt: startedAt,
            endedAt: startedAt + Int64(seconds) * 1000, durationSeconds: seconds, paragraphsRead: 0)
    }

    private static func word(_ id: Int64, savedAt: Int64) -> SavedWord {
        SavedWord(
            id: id, word: "w\(id)", sourceLang: "en", targetLang: "de", translation: "t", bookUri: "k",
            bookTitle: "T", chapterIndex: 0, paragraphIndex: 0, contextSnippet: "", savedAt: savedAt)
    }

    /// The Task 3 Library data (LibrarySummaryTests.make): today 09:00 20 min, yesterday 23:50 10 min,
    /// the 18th 10 min; words a day and 8 days ago → 40 minutes, 1 word, a 2-day streak, 20 min today (since
    /// midnight: yesterday 23:50 is yesterday's).
    private static let sessions = [
        session(1, at: utc(2026, 12, 21, 9), seconds: 1200),
        session(2, at: utc(2026, 12, 20, 23, 50), seconds: 600),
        session(3, at: utc(2026, 12, 18, 10), seconds: 600),
    ]
    private static let words = [word(1, savedAt: now - day), word(2, savedAt: now - 8 * day)]

    /// `follow`'s restart pause: counts the pauses as they begin and holds each until `open()`, or until
    /// the waiting task is cancelled.
    @MainActor final class Pauses {
        private(set) var begun = 0
        private var opened = false
        private var waiting: [UUID: CheckedContinuation<Void, Never>] = [:]

        func pause() async {
            begun += 1
            let id = UUID()
            await withTaskCancellationHandler {
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    if opened || Task.isCancelled { continuation.resume() } else { waiting[id] = continuation }
                }
            } onCancel: {
                Task { @MainActor in self.waiting.removeValue(forKey: id)?.resume() }
            }
        }

        func open() {
            opened = true
            let held = waiting.values
            waiting = [:]
            held.forEach { $0.resume() }
        }
    }

    private struct Harness {
        let model: LibrarySummaryModel
        let sessions: FakeReadingSessionRepository
        let words: FakeSavedWordRepository
        let clock: ManualMillis
        let pauses: Pauses

        var expected: LibrarySummary {
            LibrarySummary.make(sessions: sessions.recorded, words: words.stored, now: clock.now, calendar: utcCalendar)
        }

        var streamsTerminated: Int { sessions.streamsTerminated + words.streamsTerminated }
    }

    private static func harness(sessions: [ReadingSession] = sessions, words: [SavedWord] = words) -> Harness {
        let sessionRepository = FakeReadingSessionRepository()
        sessionRepository.seed(sessions)
        let wordRepository = FakeSavedWordRepository()
        wordRepository.seed(words)
        let clock = ManualMillis(now)
        let pauses = Pauses()
        let model = LibrarySummaryModel(
            sessions: sessionRepository, words: wordRepository, now: { clock.now }, calendar: { utcCalendar },
            restartPause: { await pauses.pause() })
        return Harness(model: model, sessions: sessionRepository, words: wordRepository, clock: clock, pauses: pauses)
    }

    /// Starts `follow` and waits until both lists have reached the summary.
    private static func following(_ h: Harness) async -> Task<Void, Never> {
        let model = h.model
        let task = Task { await model.follow() }
        let expected = h.expected
        await eventually { model.summary == expected && h.sessions.calls.count == 1 && h.words.calls.count == 1 }
        return task
    }

    private static func stop(_ task: Task<Void, Never>) async {
        task.cancel()
        await task.value
    }

    /// The window's repository bound: 365 calendar days, today included → the day before the first, 00:00 UTC.
    private static var horizon: Int64 { utc(2026, 12, 21, 0) - 365 * day }

    @Test("not loaded until both streams have delivered once; loaded stays after follow ends")
    func loadedAfterBothStreams() async throws {
        let h = Self.harness()
        h.sessions.deferStreams = true
        h.words.deferStreams = true
        let model = h.model
        let task = Task { await model.follow() }
        await eventually { h.sessions.calls.count == 1 && h.words.calls.count == 1 }
        #expect(!model.hasLoaded, "loaded before any list")
        h.sessions.flush()
        await eventually { model.summary.weeklyMinutes == 40 }
        #expect(!model.hasLoaded, "loaded with the sessions only")
        h.words.flush()
        await eventually { model.hasLoaded }
        #expect(model.hasLoaded)
        await Self.stop(task)
        model.refresh()
        #expect(model.hasLoaded, "a refresh after follow ended forgot the lists")
    }

    @Test("a words stream that ends before its first list counts as arrived empty; a later list replaces it")
    func wordsEndBeforeTheirFirstList() async throws {
        let h = Self.harness()
        h.words.endsAtOnceWhen = { _ in true }
        let model = h.model
        let task = Task { await model.follow() }
        defer { task.cancel() }
        await eventually { h.pauses.begun == 1 && model.summary.weeklyMinutes == 40 }
        #expect(model.hasLoaded, "a stream that ended without a list kept the summary hidden")
        #expect(
            model.summary
                == LibrarySummary.make(sessions: Self.sessions, words: [], now: Self.now, calendar: utcCalendar))

        h.words.endsAtOnceWhen = { _ in false }
        h.pauses.open()
        await eventually { model.summary.savedWordsThisWeek == 1 }
        #expect(model.summary == h.expected)
        await Self.stop(task)
    }

    @Test("a stream that has not answered yet shows nothing, even when the other one has")
    func unansweredStreamStaysUnloaded() async throws {
        let h = Self.harness()
        h.words.deferStreams = true
        let model = h.model
        let task = Task { await model.follow() }
        defer { task.cancel() }
        await eventually { model.summary.weeklyMinutes == 40 }
        try await Task.sleep(for: .milliseconds(50))
        #expect(!model.hasLoaded)
        #expect(h.pauses.begun == 0)
        await Self.stop(task)
    }

    @Test("follow observes the sessions of the last 365 days and every word; the summary from them")
    func followsBothStreams() async throws {
        let h = Self.harness()
        let task = await Self.following(h)
        defer { task.cancel() }

        #expect(h.sessions.calls == [.observe(since: Self.horizon)])
        #expect(h.words.calls == [.observeAll])
        #expect(
            h.model.summary
                == LibrarySummary.make(sessions: Self.sessions, words: Self.words, now: Self.now, calendar: utcCalendar))
        #expect(h.model.summary.weeklyMinutes == 40)
        #expect(h.model.summary.savedWordsThisWeek == 1)
        #expect(h.model.summary.streakDays == 2)
        #expect(h.model.summary.minutesToday == 20)
        await Self.stop(task)
    }

    @Test("a session recorded while following reaches the summary")
    func recordWhileFollowing() async throws {
        let h = Self.harness()
        let task = await Self.following(h)
        defer { task.cancel() }

        try await h.sessions.record(Self.session(9, at: Self.now - Self.hour, seconds: 300))

        await eventually { h.model.summary.weeklyMinutes == 45 }
        #expect(h.model.summary.minutesToday == 25)
        #expect(h.model.summary == h.expected)
        await Self.stop(task)
    }

    /// Differs 10.
    @Test("refresh reads the clock: two days later the streak is 0 and nothing is today")
    func refreshFollowsTheClock() async throws {
        let h = Self.harness()
        let task = await Self.following(h)
        defer { task.cancel() }
        try #require(h.model.summary.streakDays == 2)

        h.clock.now = Self.now + 2 * Self.day
        h.model.refresh()

        #expect(h.model.summary.streakDays == 0)
        #expect(h.model.summary.minutesToday == 0)
        #expect(h.model.summary == h.expected)
        await Self.stop(task)
    }

    // MARK: - Review Focus 4

    @Test("streams that end by themselves keep the last summary; after the pause they are made again, since from the new now")
    func streamsEndedAreObservedAgain() async throws {
        let h = Self.harness()
        let task = await Self.following(h)
        defer { task.cancel() }
        let before = h.model.summary

        h.sessions.finishStreams()
        h.words.endStreams()
        await eventually { h.pauses.begun == 2 }
        #expect(h.model.summary == before)
        #expect(h.sessions.calls == [.observe(since: Self.horizon)])
        #expect(h.words.calls == [.observeAll])

        let later = Self.now + Self.day
        h.clock.now = later
        h.sessions.seed(Self.sessions + [Self.session(9, at: later - 60_000, seconds: 300)])
        h.words.seed(Self.words + [Self.word(9, savedAt: later - 60_000)])
        h.pauses.open()

        await eventually { h.model.summary.weeklyMinutes == 45 && h.model.summary.savedWordsThisWeek == 2 }
        #expect(h.sessions.calls == [.observe(since: Self.horizon), .observe(since: Self.horizon + Self.day)])
        #expect(h.words.calls == [.observeAll, .observeAll])
        #expect(h.model.summary == h.expected)
        await Self.stop(task)
    }

    @Test("a cancellation during the pause ends follow without observing again")
    func cancelledDuringThePause() async throws {
        let h = Self.harness()
        let task = await Self.following(h)
        h.sessions.finishStreams()
        await eventually { h.pauses.begun == 1 }

        task.cancel()
        await task.value

        #expect(h.sessions.calls == [.observe(since: Self.horizon)])
        #expect(h.words.calls == [.observeAll])
    }

    @Test("cancelling follow's task ends both streams")
    func cancellingEndsStreams() async throws {
        let h = Self.harness()
        let task = await Self.following(h)
        try #require(h.streamsTerminated == 0)

        await Self.stop(task)

        #expect(h.streamsTerminated == 2)
    }

    @Test("a second follow while the first runs makes no call until the first is cancelled")
    func secondFollowWaits() async throws {
        let h = Self.harness()
        let first = await Self.following(h)
        defer { first.cancel() }
        let model = h.model

        let second = Task.immediate { await model.follow() }
        defer { second.cancel() }
        await settle()
        #expect(h.sessions.calls.count == 1)
        #expect(h.words.calls.count == 1)

        await Self.stop(first)
        await eventually { h.sessions.calls.count == 2 && h.words.calls.count == 2 }
        try await h.sessions.record(Self.session(9, at: Self.now - Self.hour, seconds: 300))
        await eventually { model.summary.weeklyMinutes == 45 }
        await Self.stop(second)
    }

    @Test("a list taken after follow's task was cancelled is dropped; only the next follow's lists reach the summary")
    func lateValueDropped() async throws {
        let h = Self.harness()
        h.sessions.deferStreams = true
        h.words.deferStreams = true
        let model = h.model
        let first = Task { await model.follow() }
        await eventually { h.sessions.calls.count == 1 && h.words.calls.count == 1 }
        // Each iteration is waiting for its first list.
        await settle()
        try #require(model.summary == .empty)

        // The lists go to the waiting iterations, which run only after the cancellation below.
        h.sessions.flush()
        h.words.flush()
        first.cancel()
        await first.value
        #expect(model.summary == .empty)

        h.sessions.seed([Self.session(9, at: Self.now - Self.hour, seconds: 300)])
        h.words.seed([])
        let second = Task { await model.follow() }
        defer { second.cancel() }
        await eventually { h.sessions.calls.count == 2 && h.words.calls.count == 2 }
        h.sessions.flush()
        h.words.flush()

        await eventually { model.summary.weeklyMinutes == 5 }
        #expect(model.summary == h.expected)
        await Self.stop(second)
    }
}

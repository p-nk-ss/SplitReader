import Foundation
import MirrolitCore
import Testing
@testable import Mirrolit

/// `AlmanacViewModel` over `FakeReadingSessionRepository` and `FakeSavedWordRepository`
/// (AlmanacViewModel.kt; Android has no test for it): the two streams, the range, the clock
/// (Differs 10) and the Words rules for a stream that ends by itself and for one caller (Review Focus 4).
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct AlmanacViewModelTests {
    private static let day: Int64 = 86_400_000
    private static let hour: Int64 = 3_600_000

    private static func utc(_ year: Int, _ month: Int, _ day: Int, _ hour: Int) -> Int64 {
        let date = utcCalendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
        return Int64((date.timeIntervalSince1970 * 1000).rounded())
    }

    /// 2026-12-21 12:00 UTC, a Monday (the Task 3 instant).
    private static let now = utc(2026, 12, 21, 12)

    private static func session(at startedAt: Int64, seconds: Int, title: String = "T") -> ReadingSession {
        ReadingSession(
            bookUri: "k", bookTitle: title, sourceLang: "en", startedAt: startedAt,
            endedAt: startedAt + Int64(seconds) * 1000, durationSeconds: seconds, paragraphsRead: 0)
    }

    private static func word(_ id: Int64, savedAt: Int64) -> SavedWord {
        SavedWord(
            id: id, word: "w\(id)", sourceLang: "en", targetLang: "de", translation: "t", bookUri: "k",
            bookTitle: "T", chapterIndex: 0, paragraphIndex: 0, contextSnippet: "", savedAt: savedAt)
    }

    /// The Task 3 sessions (AlmanacFiguresTests): today 10 min, the 18th 20 min, 2026-11-30 30 min and
    /// 2025-06-01 2 min.
    private static let sessions = [
        ReadingSession(
            id: 1, bookUri: "k", bookTitle: "T", sourceLang: "en", startedAt: utc(2026, 12, 21, 9),
            endedAt: utc(2026, 12, 21, 9) + 600_000, durationSeconds: 600, paragraphsRead: 0),
        ReadingSession(
            id: 2, bookUri: "k", bookTitle: "T", sourceLang: "en", startedAt: utc(2026, 12, 18, 10),
            endedAt: utc(2026, 12, 18, 10) + 1_200_000, durationSeconds: 1200, paragraphsRead: 0),
        ReadingSession(
            id: 3, bookUri: "k", bookTitle: "T", sourceLang: "en", startedAt: utc(2026, 11, 30, 10),
            endedAt: utc(2026, 11, 30, 10) + 1_800_000, durationSeconds: 1800, paragraphsRead: 0),
        ReadingSession(
            id: 4, bookUri: "k", bookTitle: "T", sourceLang: "en", startedAt: utc(2025, 6, 1, 10),
            endedAt: utc(2025, 6, 1, 10) + 120_000, durationSeconds: 120, paragraphsRead: 0),
    ]
    /// The Task 3 words: an hour, 8 days and 40 days ago.
    private static let words = [
        word(1, savedAt: now - hour), word(2, savedAt: now - 8 * day), word(3, savedAt: now - 40 * day),
    ]

    /// `follow`'s restart pause: counts the pauses as they begin and holds each until `open()` (every
    /// pause from now on), or until the waiting task is cancelled.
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
        let viewModel: AlmanacViewModel
        let sessions: FakeReadingSessionRepository
        let words: FakeSavedWordRepository
        let clock: ManualMillis
        let pauses: Pauses

        func expected(_ range: TimeRange) -> AlmanacFigures {
            AlmanacFigures.make(
                sessions: sessions.recorded, words: words.stored, range: range, now: clock.now, calendar: utcCalendar)
        }

        var streamsTerminated: Int { sessions.streamsTerminated + words.streamsTerminated }
    }

    private static func harness(
        sessions: [ReadingSession] = sessions, words: [SavedWord] = words
    ) -> Harness {
        let sessionRepository = FakeReadingSessionRepository()
        sessionRepository.seed(sessions)
        let wordRepository = FakeSavedWordRepository()
        wordRepository.seed(words)
        let clock = ManualMillis(now)
        let pauses = Pauses()
        let viewModel = AlmanacViewModel(
            sessions: sessionRepository, words: wordRepository, now: { clock.now }, calendar: { utcCalendar },
            restartPause: { await pauses.pause() })
        return Harness(viewModel: viewModel, sessions: sessionRepository, words: wordRepository, clock: clock, pauses: pauses)
    }

    /// Starts `follow` and waits until both lists have reached the figures.
    private static func following(_ h: Harness) async -> Task<Void, Never> {
        let viewModel = h.viewModel
        let task = Task { await viewModel.follow() }
        await eventually { viewModel.figures == h.expected(viewModel.range) && h.sessions.calls.count == 1 }
        return task
    }

    private static func stop(_ task: Task<Void, Never>) async {
        task.cancel()
        await task.value
    }

    /// The window's repository bound: 3650 calendar days, today included → the day before the first, 00:00 UTC.
    private static var horizon: Int64 { utc(2026, 12, 21, 0) - 3650 * day }

    // MARK: - The streams and the figures

    @Test("not loaded until both streams have delivered once; loaded stays after follow ends")
    func loadedAfterBothStreams() async throws {
        let h = Self.harness()
        h.sessions.deferStreams = true
        h.words.deferStreams = true
        let viewModel = h.viewModel
        let task = Task { await viewModel.follow() }
        await eventually { h.sessions.calls.count == 1 && h.words.calls.count == 1 }
        #expect(!viewModel.hasLoaded, "loaded before any list")
        h.words.flush()
        await eventually { viewModel.figures.rangeWords > 0 }
        #expect(!viewModel.hasLoaded, "loaded with the words only")
        h.sessions.flush()
        await eventually { viewModel.hasLoaded }
        #expect(viewModel.hasLoaded)
        await Self.stop(task)
        viewModel.refresh()
        #expect(viewModel.hasLoaded, "a refresh after follow ended forgot the lists")
    }

    @Test("a sessions stream that ends before its first list counts as arrived empty; a later list replaces it")
    func sessionsEndBeforeTheirFirstList() async throws {
        let h = Self.harness()
        h.sessions.deferStreams = true
        let viewModel = h.viewModel
        let task = Task { await viewModel.follow() }
        defer { task.cancel() }
        await eventually { h.sessions.calls.count == 1 && viewModel.figures.rangeWords == 1 }
        #expect(!viewModel.hasLoaded, "loaded while the sessions had not answered")

        h.sessions.finishStreams()
        await eventually { h.pauses.begun == 1 }
        #expect(viewModel.hasLoaded, "a stream that ended without a list kept the Almanac blank")
        #expect(
            viewModel.figures
                == AlmanacFigures.make(sessions: [], words: Self.words, range: .week, now: Self.now, calendar: utcCalendar))

        h.sessions.deferStreams = false
        h.pauses.open()
        await eventually { viewModel.figures.rangeMinutes == 30 }
        #expect(viewModel.figures == h.expected(.week))
        #expect(viewModel.hasLoaded)
        await Self.stop(task)
    }

    @Test("follow observes the sessions of the last 3650 days and every word; the Week figures from them")
    func followsBothStreams() async throws {
        let h = Self.harness()
        let task = await Self.following(h)
        defer { task.cancel() }

        #expect(h.sessions.calls == [.observe(since: Self.horizon)])
        #expect(h.words.calls == [.observeAll])
        #expect(
            h.viewModel.figures
                == AlmanacFigures.make(
                    sessions: Self.sessions, words: Self.words, range: .week, now: Self.now, calendar: utcCalendar))
        #expect(h.viewModel.figures.rangeMinutes == 30)
        #expect(h.viewModel.figures.rangeWords == 1)
        await Self.stop(task)
    }

    @Test("a range change gives that range's figures and makes no new stream")
    func rangeChange() async throws {
        let h = Self.harness()
        let task = await Self.following(h)
        defer { task.cancel() }

        h.viewModel.range = .month

        #expect(h.viewModel.figures.range == .month)
        #expect(h.viewModel.figures.rangeMinutes == 60)
        #expect(h.viewModel.figures == h.expected(.month))
        #expect(h.sessions.calls == [.observe(since: Self.horizon)])
        #expect(h.words.calls == [.observeAll])
        await Self.stop(task)
    }

    @Test("a session recorded while following reaches the figures")
    func recordWhileFollowing() async throws {
        let h = Self.harness()
        let task = await Self.following(h)
        defer { task.cancel() }

        try await h.sessions.record(Self.session(at: Self.now - Self.hour, seconds: 600))

        await eventually { h.viewModel.figures.rangeMinutes == 40 }
        #expect(h.viewModel.figures == h.expected(.week))
        await Self.stop(task)
    }

    /// Review Focus 2, Differs 10.
    @Test("refresh reads the clock: the next day at 12:00 has no streak and an empty last bar")
    func refreshFollowsTheClock() async throws {
        let h = Self.harness()
        let task = await Self.following(h)
        defer { task.cancel() }
        try #require(h.viewModel.figures.streak.current == 1)
        try #require(h.viewModel.figures.week.bars.last?.minutes == 10)

        h.clock.now = Self.now + Self.day
        h.viewModel.refresh()

        #expect(h.viewModel.figures.streak.current == 0)
        #expect(h.viewModel.figures.week.bars.last?.minutes == 0)
        #expect(h.viewModel.figures.week.bars.last?.day == ReadingDay(year: 2026, month: 12, day: 22))
        await Self.stop(task)
    }

    @Test("no sessions and no words: no data")
    func noData() async throws {
        let h = Self.harness(sessions: [], words: [])
        let task = await Self.following(h)
        defer { task.cancel() }

        #expect(!h.viewModel.figures.hasData)
        #expect(h.viewModel.figures == h.expected(.week))
        await Self.stop(task)
    }

    // MARK: - Review Focus 4

    @Test("streams that end by themselves keep the last figures; after the pause they are made again, since from the new now")
    func streamsEndedAreObservedAgain() async throws {
        let h = Self.harness()
        let task = await Self.following(h)
        defer { task.cancel() }
        let before = h.viewModel.figures

        h.sessions.finishStreams()
        h.words.endStreams()
        await eventually { h.pauses.begun == 2 }
        #expect(h.viewModel.figures == before)
        #expect(h.sessions.calls == [.observe(since: Self.horizon)])
        #expect(h.words.calls == [.observeAll])

        let later = Self.now + Self.day
        h.clock.now = later
        h.sessions.seed(Self.sessions + [Self.session(at: later - 60_000, seconds: 300)])
        h.words.seed(Self.words + [Self.word(9, savedAt: later - 60_000)])
        h.pauses.open()

        await eventually { h.viewModel.figures.rangeMinutes == 35 && h.viewModel.figures.rangeWords == 2 }
        #expect(h.sessions.calls == [.observe(since: Self.horizon), .observe(since: Self.horizon + Self.day)])
        #expect(h.words.calls == [.observeAll, .observeAll])
        #expect(h.viewModel.figures == h.expected(.week))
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
        let viewModel = h.viewModel

        let second = Task.immediate { await viewModel.follow() }
        defer { second.cancel() }
        await settle()
        #expect(h.sessions.calls.count == 1)
        #expect(h.words.calls.count == 1)

        await Self.stop(first)
        await eventually { h.sessions.calls.count == 2 && h.words.calls.count == 2 }
        try await h.sessions.record(Self.session(at: Self.now - Self.hour, seconds: 600))
        await eventually { viewModel.figures.rangeMinutes == 40 }
        await Self.stop(second)
    }

    @Test("a list taken after follow's task was cancelled is dropped; only the next follow's lists reach the figures")
    func lateValueDropped() async throws {
        let h = Self.harness()
        h.sessions.deferStreams = true
        h.words.deferStreams = true
        let viewModel = h.viewModel
        let first = Task { await viewModel.follow() }
        await eventually { h.sessions.calls.count == 1 && h.words.calls.count == 1 }
        // Each iteration is waiting for its first list.
        await settle()
        let empty = AlmanacFigures.make(sessions: [], words: [], range: .week, now: Self.now, calendar: utcCalendar)
        try #require(viewModel.figures == empty)

        // The lists go to the waiting iterations, which run only after the cancellation below.
        h.sessions.flush()
        h.words.flush()
        first.cancel()
        await first.value
        #expect(viewModel.figures == empty)

        let newer = [Self.session(at: Self.now - Self.hour, seconds: 300)]
        h.sessions.seed(newer)
        h.words.seed([])
        let second = Task { await viewModel.follow() }
        defer { second.cancel() }
        await eventually { h.sessions.calls.count == 2 && h.words.calls.count == 2 }
        h.sessions.flush()
        h.words.flush()

        await eventually { viewModel.figures.rangeMinutes == 5 }
        #expect(viewModel.figures == h.expected(.week))
        await Self.stop(second)
    }

    @Test("10,000 sessions: the figures are right and a recompute is timed")
    func largeHistory() async throws {
        let many = (0..<10_000).map { (i: Int) -> ReadingSession in
            let startedAt: Int64 = Self.now - Int64(i) * 6 * Self.hour
            let lang = i % 2 == 0 ? "en" : "de"
            return ReadingSession(
                id: Int64(i + 1), bookUri: "k", bookTitle: "Book \(i % 12)", sourceLang: lang,
                startedAt: startedAt, endedAt: startedAt + 60_000, durationSeconds: 60, paragraphsRead: 0)
        }
        let h = Self.harness(sessions: many, words: [])
        let viewModel = h.viewModel
        viewModel.range = .all
        let task = Task { await viewModel.follow() }
        defer { task.cancel() }
        // A cheap condition: `eventually` evaluates it on every one of its passes.
        await eventually { viewModel.figures.rangeMinutes == 10_000 }
        #expect(viewModel.figures == h.expected(.all))
        // 2500 days of 4 one-minute sessions; All time reaches 3650 days back.
        #expect(h.viewModel.figures.rangeMinutes == 10_000)
        #expect(h.viewModel.figures.timeByBook.count == 8)

        let clock = ContinuousClock()
        let elapsed = clock.measure { h.viewModel.refresh() }
        print("AlmanacViewModelTests.largeHistory: one refresh over 10,000 sessions took \(elapsed)")
        await Self.stop(task)
    }
}

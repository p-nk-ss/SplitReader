import MirrolitCore
import SwiftUI
import Testing
import UIKit
@testable import Mirrolit

/// The Library's reading summary hosted in `LibraryScreen` over `LibraryHarness` and fake session and
/// word repositories (HomeSections.kt GreetingBlock, StreakRibbon, HeroLastOpenedCard; Differs 11–12):
/// the line, the ribbon's label and value, "+N MIN TODAY", the ribbon during a search, no summary above
/// an empty library, and the ribbon's two rows on compact width (Review Focus 5).
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct LibrarySummaryViewTests {
    private static let phone = CGSize(width: 393, height: 852)
    private static let tablet = CGSize(width: 1194, height: 834)
    private static let day: Int64 = 86_400_000
    private static let hour: Int64 = 3_600_000

    private static func utc(_ year: Int, _ month: Int, _ day: Int, _ hour: Int) -> Int64 {
        let date = utcCalendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
        return Int64((date.timeIntervalSince1970 * 1000).rounded())
    }

    /// 2026-12-21 12:00 UTC.
    private static let now = utc(2026, 12, 21, 12)

    private static func session(_ id: Int64, at startedAt: Int64, seconds: Int) -> ReadingSession {
        ReadingSession(
            id: id, bookUri: key(1), bookTitle: "B", sourceLang: "en", startedAt: startedAt,
            endedAt: startedAt + Int64(seconds) * 1000, durationSeconds: seconds, paragraphsRead: 0)
    }

    private static func word(_ id: Int64, savedAt: Int64) -> SavedWord {
        SavedWord(
            id: id, word: "w\(id)", sourceLang: "en", targetLang: "de", translation: "t", bookUri: key(1),
            bookTitle: "B", chapterIndex: 0, paragraphIndex: 0, contextSnippet: "", savedAt: savedAt)
    }

    /// Today 09:00 12 min and yesterday 10:00 30 min (26 h ago: outside "today"): 42 minutes this week,
    /// a 2-day streak, 12 minutes today.
    private static let sessions = [
        session(1, at: utc(2026, 12, 21, 9), seconds: 720),
        session(2, at: utc(2026, 12, 20, 10), seconds: 1800),
    ]
    private static let words = [
        word(1, savedAt: now - hour), word(2, savedAt: now - 2 * hour), word(3, savedAt: now - 3 * day),
    ]

    private static func model(_ sessions: [ReadingSession], _ words: [SavedWord]) -> LibrarySummaryModel {
        let sessionRepository = FakeReadingSessionRepository()
        sessionRepository.seed(sessions)
        let wordRepository = FakeSavedWordRepository()
        wordRepository.seed(words)
        return LibrarySummaryModel(
            sessions: sessionRepository, words: wordRepository, now: { now }, calendar: { utcCalendar },
            restartPause: {})
    }

    /// A Library of `books` books (the first started when `started`), hosted at `size`.
    private static func withLibrary(
        books: Int = 1, started: Bool = false, sessions: [ReadingSession] = [], words: [SavedWord] = [],
        size: CGSize = phone, regular: Bool = false,
        _ body: (HostedTree, LibraryHarness) async throws -> Void
    ) async throws {
        let library = FakeBookLibraryRepository()
        for n in 0..<books { library.put(key(n + 1), title: "Book \(n + 1)", chapterCount: 10) }
        let h = try LibraryHarness(library: library)
        defer { h.close() }
        if started { h.preferences.saveProgress(key(1), 0.3) }
        await eventually { h.viewModel.hasLoaded && h.viewModel.books.count == books }
        let summary = Self.model(sessions, words)
        var view = AnyView(LibraryScreen(
            viewModel: h.viewModel, summary: summary, appearance: LiveAppearance(preferences: FakeReadingPreferences()),
            makeReader: { _ in fatalError("no reader in these tests") }))
        if regular { view = AnyView(view.environment(\.horizontalSizeClass, .regular)) }
        try await HostedTree.host(UIHostingController(rootView: view), size: size) { tree in
            try await body(tree, h)
        }
    }

    private static func frame(_ element: HostedTree.Element?) throws -> CGRect {
        try #require(element).node.accessibilityFrame
    }

    @MainActor @Observable final class Phase {
        var value: ScenePhase = .active
    }

    /// The Library under a scene phase the test sets.
    private struct PhaseHost: View {
        let phase: Phase
        let screen: LibraryScreen

        var body: some View { screen.environment(\.scenePhase, phase.value) }
    }

    /// A started one-book Library over `sessions` (and the test's words) with the summary's clock and
    /// repositories given, hosted under `phase` on a phone.
    private static func withSummary(
        sessions: FakeReadingSessionRepository, words: FakeSavedWordRepository, clock: ManualMillis, phase: Phase,
        _ body: (HostedTree) async throws -> Void
    ) async throws {
        let library = FakeBookLibraryRepository()
        library.put(key(1), title: "Book 1", chapterCount: 10)
        let h = try LibraryHarness(library: library)
        defer { h.close() }
        h.preferences.saveProgress(key(1), 0.3)
        await eventually { h.viewModel.hasLoaded && h.viewModel.books.count == 1 }
        let summary = LibrarySummaryModel(
            sessions: sessions, words: words, now: { clock.now }, calendar: { utcCalendar }, restartPause: {})
        let screen = LibraryScreen(
            viewModel: h.viewModel, summary: summary, appearance: LiveAppearance(preferences: FakeReadingPreferences()),
            makeReader: { _ in fatalError("no reader in these tests") })
        try await HostedTree.host(UIHostingController(rootView: PhaseHost(phase: phase, screen: screen)), size: phone) { tree in
            try await body(tree)
        }
    }

    @Test("before both streams have delivered: no line, no ribbon, no +N MIN TODAY; then all three")
    func nothingBeforeTheFirstLists() async throws {
        let sessions = FakeReadingSessionRepository()
        sessions.seed(Self.sessions)
        sessions.deferStreams = true
        let words = FakeSavedWordRepository()
        words.seed(Self.words)
        words.deferStreams = true
        try await Self.withSummary(sessions: sessions, words: words, clock: ManualMillis(Self.now), phase: Phase()) { tree in
            await tree.settle { _ in tree.element("continue_reading_card") != nil }
            await tree.settle(passes: 20)
            try #require(sessions.calls.count == 1 && words.calls.count == 1, "precondition: following")
            #expect(tree.element("library_streak") == nil, "the ribbon before the first lists")

            sessions.flush()
            await tree.settle(passes: 20)
            #expect(tree.element("library_streak") == nil, "the ribbon with the words' list still out")
            #expect(tree.element("continue_minutes_today") == nil, "+N MIN TODAY with the words' list still out")

            words.flush()
            await tree.settle { _ in tree.element("continue_minutes_today") != nil }
            #expect(tree.element("library_streak")?.value == "42/180m")
            #expect(tree.element("library_stats_line") != nil)
            #expect(tree.element("continue_minutes_today")?.label == "+12 MIN TODAY")
        }
    }

    @Test("the scene becoming active refreshes the summary from the clock")
    func activeSceneRefreshes() async throws {
        let sessions = FakeReadingSessionRepository()
        sessions.seed(Self.sessions)
        let words = FakeSavedWordRepository()
        let clock = ManualMillis(Self.now)
        let phase = Phase()
        try await Self.withSummary(sessions: sessions, words: words, clock: clock, phase: phase) { tree in
            await tree.settle { _ in tree.element("continue_minutes_today") != nil }
            try #require(tree.element("continue_minutes_today")?.label == "+12 MIN TODAY")

            phase.value = .background
            await tree.settle(passes: 20)
            clock.now = Self.now + 2 * Self.day
            phase.value = .active

            await tree.settle { _ in tree.element("continue_minutes_today") == nil }
            #expect(tree.element("continue_minutes_today") == nil, "today's minutes two days later")
            #expect(tree.element("library_streak")?.label == "Start your streak")
        }
    }

    @Test("no sessions and no words: no line; the ribbon reads Start your streak, 0/180m")
    func nothingYet() async throws {
        try await Self.withLibrary { tree, _ in
            #expect(await tree.settle { _ in tree.element("library_streak") != nil })
            let ribbon = try #require(tree.element("library_streak"))
            #expect(ribbon.label == "Start your streak")
            #expect(ribbon.value == "0/180m")
            #expect(tree.element("library_stats_line") == nil)
        }
    }

    @Test("42 minutes this week, 3 words, a 2-day streak, 12 minutes today: the line, the ribbon, +12 MIN TODAY")
    func withFigures() async throws {
        try await Self.withLibrary(started: true, sessions: Self.sessions, words: Self.words) { tree, _ in
            #expect(await tree.settle { _ in tree.element("continue_minutes_today") != nil })
            #expect(tree.element("library_stats_line")?.label == "42 minutes of reading this week · 3 words saved.")
            let ribbon = try #require(tree.element("library_streak"))
            #expect(ribbon.label == "2-day streak · keep it warm")
            #expect(ribbon.value == "42/180m")
            #expect(tree.element("continue_minutes_today")?.label == "+12 MIN TODAY")
        }
    }

    @Test("while a search runs the ribbon stays")
    func ribbonWhileSearching() async throws {
        try await Self.withLibrary(started: true, sessions: Self.sessions, words: Self.words) { tree, h in
            #expect(await tree.settle { _ in tree.element("continue_minutes_today") != nil })
            h.viewModel.query = "Book"
            #expect(await tree.settle { _ in tree.element("continue_reading_card") == nil })
            #expect(tree.element("library_streak")?.value == "42/180m")
        }
    }

    /// The user's answer of 2026-12-23 (4D Q12): the reading history stays in the Almanac.
    @Test("an empty library with sessions and words: no line, no ribbon; the first book brings them")
    func noSummaryAboveEmptyLibrary() async throws {
        try await Self.withLibrary(books: 0, sessions: Self.sessions, words: Self.words) { tree, h in
            let emptyLabel = "Your library is empty"
            #expect(await tree.settle { _ in tree.elements().contains { $0.label == emptyLabel } })
            // Long enough for both streams to have delivered (they answer at once).
            await tree.settle(passes: 60)
            #expect(tree.element("library_streak") == nil, "the ribbon above an empty library")
            #expect(tree.element("library_stats_line") == nil, "the line above an empty library")
            #expect(tree.element("continue_minutes_today") == nil)

            h.library.put(key(1), title: "Book 1", chapterCount: 10)
            #expect(await tree.settle { _ in tree.element("library_streak") != nil })
            #expect(tree.element("library_streak")?.value == "42/180m")
            #expect(tree.element("library_stats_line")?.label == "42 minutes of reading this week · 3 words saved.")
        }
    }

    /// Review Focus 5. The bars are decorative (not in the tree), so the rows are told by the ribbon's
    /// height: the compact ribbon has a second row (the bars and the ratio, at least the 6 pt bars and
    /// the 12 pt spacing) that the regular one has not.
    @Test("compact: the bars sit below the label (two rows); regular: one row")
    func ribbonRows() async throws {
        var compact = CGRect.zero
        try await Self.withLibrary(sessions: Self.sessions) { tree, _ in
            #expect(await tree.settle { _ in tree.element("library_streak") != nil })
            compact = try Self.frame(tree.element("library_streak"))
        }
        var regular = CGRect.zero
        try await Self.withLibrary(sessions: Self.sessions, size: Self.tablet, regular: true) { tree, _ in
            #expect(await tree.settle { _ in tree.element("library_streak") != nil })
            regular = try Self.frame(tree.element("library_streak"))
        }
        #expect(compact.height >= regular.height + 18, "compact \(compact), regular \(regular)")
        #expect(regular.height < 1.5 * 30 + 24, "one row: the 30 pt flame and the padding, \(regular)")
    }
}

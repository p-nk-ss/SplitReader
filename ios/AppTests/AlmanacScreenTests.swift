import MirrolitCore
import SwiftUI
import Testing
import UIKit
@testable import Mirrolit

/// The Almanac screen (AlmanacScreen.kt with Differs 6–11) hosted over a real `AlmanacViewModel` and
/// fake repositories: what it shows, the empty state in every range, and the arrangement by size class
/// and at the extremes (Review Focus 3 and 5).
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct AlmanacScreenTests {
    private static let phone = CGSize(width: 393, height: 852)
    private static let tablet = CGSize(width: 1194, height: 834)
    private static let small = CGSize(width: 320, height: 568)
    private static let day: Int64 = 86_400_000
    private static let hour: Int64 = 3_600_000

    private static func utc(_ year: Int, _ month: Int, _ day: Int, _ hour: Int) -> Int64 {
        let date = utcCalendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
        return Int64((date.timeIntervalSince1970 * 1000).rounded())
    }

    /// 2026-12-21 12:00 UTC, a Monday (the Task 3 instant).
    private static let now = utc(2026, 12, 21, 12)

    private static func session(
        _ id: Int64, at startedAt: Int64, seconds: Int, title: String = "T", lang: String = "en"
    ) -> ReadingSession {
        ReadingSession(
            id: id, bookUri: "k", bookTitle: title, sourceLang: lang, startedAt: startedAt,
            endedAt: startedAt + Int64(seconds) * 1000, durationSeconds: seconds, paragraphsRead: 0)
    }

    private static func word(_ id: Int64, savedAt: Int64) -> SavedWord {
        SavedWord(
            id: id, word: "w\(id)", sourceLang: "en", targetLang: "de", translation: "t", bookUri: "k",
            bookTitle: "T", chapterIndex: 0, paragraphIndex: 0, contextSnippet: "", savedAt: savedAt)
    }

    /// The Task 3 data: today 10 min, the 18th 20 min, 2026-11-30 30 min, 2025-06-01 2 min; words an
    /// hour, 8 days and 40 days ago.
    private static let sessions = [
        session(1, at: utc(2026, 12, 21, 9), seconds: 600),
        session(2, at: utc(2026, 12, 18, 10), seconds: 1200),
        session(3, at: utc(2026, 11, 30, 10), seconds: 1800),
        session(4, at: utc(2025, 6, 1, 10), seconds: 120),
    ]
    private static let words = [
        word(1, savedAt: now - hour), word(2, savedAt: now - 8 * day), word(3, savedAt: now - 40 * day),
    ]

    private static func viewModel(_ sessions: [ReadingSession], _ words: [SavedWord] = []) -> AlmanacViewModel {
        let sessionRepository = FakeReadingSessionRepository()
        sessionRepository.seed(sessions)
        let wordRepository = FakeSavedWordRepository()
        wordRepository.seed(words)
        return AlmanacViewModel(
            sessions: sessionRepository, words: wordRepository, now: { now }, calendar: { utcCalendar },
            restartPause: {})
    }

    /// Hosts the screen at `size`; `regular` sets the horizontal size class to regular.
    private static func withScreen(
        _ viewModel: AlmanacViewModel, size: CGSize = phone, regular: Bool = false,
        dynamicType: DynamicTypeSize? = nil, theme: ReaderThemeKey = .PAPER,
        _ body: (HostedTree) async throws -> Void
    ) async throws {
        let preferences = FakeReadingPreferences()
        preferences.updateAppearance { var appearance = $0; appearance.theme = theme; return appearance }
        let appearance = LiveAppearance(preferences: preferences)
        var view = AnyView(AlmanacScreen(viewModel: viewModel, appearance: appearance))
        if regular { view = AnyView(view.environment(\.horizontalSizeClass, .regular)) }
        if let dynamicType { view = AnyView(view.dynamicTypeSize(dynamicType)) }
        try await HostedTree.host(UIHostingController(rootView: view), size: size, body)
    }

    /// The accessibility node (an element or a container) with `identifier`.
    private static func node(_ tree: HostedTree, _ identifier: String) -> NSObject? {
        var seen = Set<ObjectIdentifier>()
        func visit(_ node: NSObject) -> NSObject? {
            guard seen.insert(ObjectIdentifier(node)).inserted else { return nil }
            if node.responds(to: NSSelectorFromString("accessibilityIdentifier")),
               node.value(forKey: "accessibilityIdentifier") as? String == identifier {
                return node
            }
            if node.isAccessibilityElement { return nil }
            var children: [NSObject] = []
            if let elements = node.accessibilityElements as? [NSObject] {
                children = elements
            } else {
                let count = node.accessibilityElementCount()
                if count != NSNotFound, count > 0 {
                    children = (0..<count).compactMap { node.accessibilityElement(at: $0) as? NSObject }
                }
            }
            if let view = node as? UIView, !view.isHidden { children += view.subviews }
            for child in children {
                if let found = visit(child) { return found }
            }
            return nil
        }
        return visit(tree.window)
    }

    private static func frame(_ tree: HostedTree, _ identifier: String) throws -> CGRect {
        let found = try #require(Self.node(tree, identifier), "no \(identifier)")
        return found.accessibilityFrame
    }

    /// Selects the segment labelled `label` of the range picker (what a tap on it does).
    private static func select(_ label: String, _ tree: HostedTree) throws {
        func find(_ view: UIView) -> UISegmentedControl? {
            if let control = view as? UISegmentedControl { return control }
            for subview in view.subviews { if let found = find(subview) { return found } }
            return nil
        }
        let control = try #require(find(tree.window), "no segmented control")
        let index = try #require(
            (0..<control.numberOfSegments).first { control.titleForSegment(at: $0) == label }, "no segment \(label)")
        control.selectedSegmentIndex = index
        control.sendActions(for: .valueChanged)
    }

    private static let cardIdentifiers = [
        "almanac_streak", "almanac_stat_minutes", "almanac_stat_pages", "almanac_stat_words",
        "almanac_week_chart", "almanac_heatmap", "almanac_books", "almanac_languages",
    ]

    private static func loaded(_ tree: HostedTree) async {
        await tree.settle { _ in tree.element("almanac_heatmap") != nil && tree.element("almanac_book_0") != nil }
    }

    // MARK: - Empty

    /// Review Focus 5: the empty state in every range.
    @Test("no data: the empty card's texts and no cards, in every range; a segment sets the range")
    func emptyInEveryRange() async throws {
        let viewModel = Self.viewModel([])
        try await Self.withScreen(viewModel) { tree in
            await tree.settle { _ in tree.element("almanac_empty_title") != nil }
            for label in ["Month", "Year", "All time", "Week"] {
                try Self.select(label, tree)
                await tree.settle { _ in viewModel.figures.range.label == label }
                if label == "Month" { #expect(viewModel.range == .month) }
                #expect(viewModel.range.label == label)
                #expect(tree.element("almanac_empty_title")?.label == "Open a book to start tracking your reading.", "\(label)")
                #expect(
                    tree.element("almanac_empty_body")?.label == "Your streak, minutes, and word counts will appear here.",
                    "\(label)")
                #expect(tree.labels().contains("BEGIN"), "\(label)")
                #expect(tree.element("almanac_streak") == nil, "\(label)")
                #expect(Self.node(tree, "almanac_week_chart") == nil, "\(label)")
                #expect(tree.element("almanac_heatmap") == nil, "\(label)")
            }
        }
    }

    @Test("before both streams have delivered: neither the empty card nor any card; then the cards")
    func nothingBeforeTheFirstLists() async throws {
        let sessionRepository = FakeReadingSessionRepository()
        sessionRepository.seed(Self.sessions)
        sessionRepository.deferStreams = true
        let wordRepository = FakeSavedWordRepository()
        wordRepository.deferStreams = true
        let viewModel = AlmanacViewModel(
            sessions: sessionRepository, words: wordRepository, now: { Self.now }, calendar: { utcCalendar },
            restartPause: {})
        try await Self.withScreen(viewModel) { tree in
            await tree.settle { _ in tree.element("almanac_range") != nil }
            await tree.settle(passes: 20)
            try #require(sessionRepository.calls.count == 1 && wordRepository.calls.count == 1, "precondition: following")
            #expect(Self.node(tree, "almanac_empty") == nil, "the empty card before the first lists")
            #expect(tree.element("almanac_empty_title") == nil)

            sessionRepository.flush()
            await tree.settle(passes: 20)
            #expect(tree.element("almanac_streak") == nil, "the cards with the words' list still out")

            wordRepository.flush()
            await tree.settle { _ in tree.element("almanac_streak") != nil }
            #expect(tree.element("almanac_streak") != nil)
            #expect(tree.element("almanac_empty_title") == nil)
        }
    }

    // MARK: - The Task 3 data

    @Test("Week: the streak, the three stat blocks, the heatmap, the first book and language")
    func weekFigures() async throws {
        let viewModel = Self.viewModel(Self.sessions, Self.words)
        try await Self.withScreen(viewModel) { tree in
            await Self.loaded(tree)

            #expect(tree.element("almanac_empty") == nil)
            #expect(tree.element("almanac_empty_title") == nil)
            let streak = try #require(tree.element("almanac_streak"))
            #expect(streak.label == "1 day streak")
            #expect(streak.value == "Longest: 1 day · keep going to beat it.")
            #expect(tree.element("almanac_stat_minutes")?.label == "30 minutes")
            #expect(tree.element("almanac_stat_minutes")?.value == "of 180 this week")
            #expect(tree.element("almanac_stat_pages")?.label == "60 pages")
            #expect(tree.element("almanac_stat_pages")?.value == "this week")
            #expect(tree.element("almanac_stat_words")?.label == "1 word")
            #expect(tree.element("almanac_stat_words")?.value == "saved this week")
            // 2026-11-30, the 18th and today; 2025-06-01 is outside the 26 weeks (Differs 7).
            #expect(tree.element("almanac_heatmap")?.label == "LAST 26 WEEKS")
            #expect(tree.element("almanac_heatmap")?.value == "3 ACTIVE DAYS · 60 MIN")
            #expect(tree.element("almanac_book_0")?.label == "T")
            #expect(tree.element("almanac_book_0")?.value == "30M")
            #expect(tree.element("almanac_lang_0")?.label == "EN")
            #expect(tree.element("almanac_lang_0")?.value == "30 MIN")
            #expect(Self.node(tree, "almanac_week_chart") != nil)
        }
    }

    @Test("All time: the captions say all time")
    func allTimeCaptions() async throws {
        let viewModel = Self.viewModel(Self.sessions, Self.words)
        try await Self.withScreen(viewModel) { tree in
            await Self.loaded(tree)
            try Self.select("All time", tree)
            await tree.settle { _ in tree.element("almanac_stat_minutes")?.value == "all time" }

            #expect(viewModel.range == .all)
            #expect(tree.element("almanac_stat_minutes")?.value == "all time")
            #expect(tree.element("almanac_stat_minutes")?.label == "62 minutes")
            #expect(tree.element("almanac_stat_words")?.value == "saved all time")
            // The heatmap ignores the range.
            #expect(tree.element("almanac_heatmap")?.value == "3 ACTIVE DAYS · 60 MIN")
        }
    }

    // MARK: - Review Focus 3

    @Test("books under a minute are listed with 0M; two 30 s books alone are no data")
    func booksUnderAMinute() async throws {
        let a = Self.session(1, at: Self.now - Self.hour, seconds: 30, title: "A")
        let b = Self.session(2, at: Self.now - Self.day, seconds: 30, title: "B")
        let c = Self.session(3, at: Self.now - 2 * Self.hour, seconds: 1200, title: "C")
        try await Self.withScreen(Self.viewModel([a, b, c])) { tree in
            await tree.settle { _ in tree.element("almanac_book_2") != nil }
            #expect(tree.element("almanac_book_0")?.label == "C")
            #expect(tree.element("almanac_book_0")?.value == "20M")
            #expect(tree.element("almanac_book_1")?.value == "0M")
            #expect(tree.element("almanac_book_2")?.value == "0M")
        }
        try await Self.withScreen(Self.viewModel([a, b])) { tree in
            await tree.settle { _ in tree.element("almanac_empty_title") != nil }
            #expect(tree.element("almanac_empty_title") != nil)
            #expect(tree.element("almanac_book_0") == nil)
        }
    }

    @Test("the language und is UNKNOWN")
    func unknownLanguage() async throws {
        let viewModel = Self.viewModel([Self.session(1, at: Self.now - Self.hour, seconds: 600, lang: "und")])
        try await Self.withScreen(viewModel) { tree in
            await tree.settle { _ in tree.element("almanac_lang_0") != nil }
            #expect(tree.element("almanac_lang_0")?.label == "UNKNOWN")
            #expect(tree.element("almanac_lang_0")?.value == "10 MIN")
        }
    }

    // MARK: - The arrangement (Review Focus 5)

    @Test("compact: one card per row in Android's order, each from the same left edge")
    func compactArrangement() async throws {
        try await Self.withScreen(Self.viewModel(Self.sessions, Self.words)) { tree in
            await Self.loaded(tree)
            let order = [
                "almanac_streak", "almanac_stat_minutes", "almanac_week_chart", "almanac_heatmap", "almanac_books",
                "almanac_languages",
            ]
            let frames = try order.map { try Self.frame(tree, $0) }
            for (above, below) in zip(frames, frames.dropFirst()) {
                #expect(above.maxY <= below.minY, "\(above) above \(below)")
            }
            for (identifier, frame) in zip(order, frames) {
                #expect(abs(frame.minX - frames[0].minX) <= 1, "\(identifier) \(frame)")
            }
            // The three stat blocks share a row, in order.
            let minutes = try Self.frame(tree, "almanac_stat_minutes")
            let pages = try Self.frame(tree, "almanac_stat_pages")
            let words = try Self.frame(tree, "almanac_stat_words")
            #expect(abs(minutes.midY - pages.midY) <= 1 && abs(pages.midY - words.midY) <= 1)
            #expect(minutes.maxX <= pages.minX && pages.maxX <= words.minX)
            #expect(abs(frames[0].minX - 16) <= 1)
        }
    }

    @Test("regular: the streak beside the stat blocks at 1.4 : 1; the chart beside the heatmap at 1 : 1.6")
    func regularArrangement() async throws {
        try await Self.withScreen(Self.viewModel(Self.sessions, Self.words), size: Self.tablet, regular: true) { tree in
            await Self.loaded(tree)
            let streak = try Self.frame(tree, "almanac_streak")
            let minutes = try Self.frame(tree, "almanac_stat_minutes")
            let words = try Self.frame(tree, "almanac_stat_words")
            #expect(abs(streak.midY - minutes.midY) <= 1, "\(streak) \(minutes)")
            #expect(abs(words.midY - minutes.midY) <= 1)
            #expect(abs(streak.width / minutes.width - 1.4) <= 0.05, "\(streak.width) / \(minutes.width)")
            let week = try Self.frame(tree, "almanac_week_chart")
            let heatmap = try Self.frame(tree, "almanac_heatmap")
            #expect(abs(week.midY - heatmap.midY) <= 1, "\(week) \(heatmap)")
            #expect(week.minY >= streak.maxY)
            #expect(abs(heatmap.width / week.width - 1.6) <= 0.05, "\(heatmap.width) / \(week.width)")
            let books = try Self.frame(tree, "almanac_books")
            let languages = try Self.frame(tree, "almanac_languages")
            #expect(abs(books.midY - languages.midY) <= 1)
            #expect(books.minY >= week.maxY)
            #expect(abs(books.width / languages.width - 1.5) <= 0.05)
        }
    }

    /// Pins the frames and the label's figure; the label does not change when the drawn value shrinks
    /// or truncates (the visible fit is in the screenshots).
    @Test("320 pt at the largest text size: every card within the width, the minutes' label carries the figure")
    func narrowLargestText() async throws {
        try await Self.withScreen(
            Self.viewModel(Self.sessions, Self.words), size: Self.small, dynamicType: .accessibility5
        ) { tree in
            await Self.loaded(tree)
            for identifier in Self.cardIdentifiers + ["almanac_book_0", "almanac_lang_0"] {
                let frame = try Self.frame(tree, identifier)
                #expect(frame.minX >= 0 && frame.maxX <= 320, "\(identifier) \(frame)")
            }
            #expect(tree.element("almanac_stat_minutes")?.label == "30 minutes")
        }
    }

    /// Pins the labels' figures (no grouping separator) and the blocks' frames, not the drawn value's fit.
    @Test("4-digit figures: the labels read 1234 minutes and 2468 pages; the blocks within the screen")
    func fourDigits() async throws {
        // Six days of 200 minutes and 34 minutes today.
        let sessions = (1...6).map { Self.session(Int64($0), at: Self.now - Int64($0) * Self.day, seconds: 200 * 60) }
            + [Self.session(7, at: Self.now - Self.hour, seconds: 34 * 60)]
        try await Self.withScreen(Self.viewModel(sessions)) { tree in
            await Self.loaded(tree)
            #expect(tree.element("almanac_stat_minutes")?.label == "1234 minutes")
            #expect(tree.element("almanac_stat_pages")?.label == "2468 pages")
            for identifier in ["almanac_stat_minutes", "almanac_stat_pages", "almanac_stat_words"] {
                let frame = try Self.frame(tree, identifier)
                #expect(frame.minX >= 0 && frame.maxX <= Self.phone.width, "\(identifier) \(frame)")
            }
        }
    }

    @Test("a 200-character title stays within its card")
    func longTitle() async throws {
        let title = String(repeating: "Long title ", count: 20).prefix(200)
        let viewModel = Self.viewModel([Self.session(1, at: Self.now - Self.hour, seconds: 600, title: String(title))])
        try await Self.withScreen(viewModel) { tree in
            await Self.loaded(tree)
            let card = try Self.frame(tree, "almanac_books")
            let row = try Self.frame(tree, "almanac_book_0")
            #expect(tree.element("almanac_book_0")?.label == String(title))
            // Fixed bounds: the screen's 16 pt side padding and the card's 14 pt.
            #expect(row.minX >= 30 - 1 && row.maxX <= Self.phone.width - 30 + 1, "\(row)")
            #expect(card.maxX <= Self.phone.width)
        }
    }

    // MARK: - The week chart's captions (fix round 1)

    /// Today (Monday 2026-12-21) the tallest of the seven bars, in the rightmost column.
    private static var weekChart: WeekChart {
        let today = ReadingDay(year: 2026, month: 12, day: 21)
        let minutes = [10, 20, 5, 0, 15, 30, 70]
        let daily = minutes.enumerated().map { DailyMinutes(day: today.adding(days: $0.offset - 6), minutes: $0.element) }
        return WeekChart.make(daily: daily, today: today)
    }

    /// Hosts the week card alone, 20 pt inside a `bg` frame `width` wide.
    private static func withWeekCard(
        width: CGFloat, dynamicType: DynamicTypeSize, _ body: (HostedTree, ReaderPalette) async throws -> Void
    ) async throws {
        let palette = ReaderPalette.of(.PAPER)
        let view = VStack(spacing: 0) {
            AlmanacWeekCard(week: weekChart, palette: palette)
            Spacer(minLength: 0)
        }
        .padding(20)
        .frame(width: width, height: 900)
        .background(Color(palette.bg))
        .dynamicTypeSize(dynamicType)
        try await HostedTree.host(UIHostingController(rootView: view), size: CGSize(width: width, height: 900)) { tree in
            await tree.settle { _ in tree.labels().contains("THIS WEEK") && tree.labels().contains("Monday") }
            try await body(tree, palette)
        }
    }

    private static func farthest(_ pixels: [WordDetailTests.RGB], from color: UIColor) -> Double {
        let ground = WordDetailTests.rgb(color)
        return pixels.map { WordDetailTests.distance($0, ground) }.max() ?? 0
    }

    @Test("320 pt at the largest text size: nothing drawn beside the title or outside the week card")
    func weekCaptionsAtLargestText() async throws {
        try await Self.withWeekCard(width: 320, dynamicType: .accessibility5) { tree, palette in
            let title = try #require(tree.elements().first { $0.label == "THIS WEEK" }).node.accessibilityFrame
            let card = try Self.frame(tree, "almanac_week_chart")
            // The title's band, right of the title, to the card's inner edge: the card's fill only.
            let beside = CGRect(x: title.maxX + 2, y: title.minY, width: card.maxX - 15 - title.maxX - 2, height: title.height)
            try #require(beside.width > 20, "\(title) in \(card)")
            #expect(Self.farthest(WordDetailTests.pixels(tree.window, in: beside), from: palette.bg2) < 40, "\(beside)")
            // The card's 20 pt margin above and beside it (fixed bounds: the card's own frame grows with
            // anything drawn outside it): the ground only.
            let above = CGRect(x: 0, y: 0, width: 320, height: 19)
            let left = CGRect(x: 0, y: 0, width: 19, height: 900)
            let right = CGRect(x: 301, y: 0, width: 19, height: 900)
            for strip in [above, left, right] {
                #expect(Self.farthest(WordDetailTests.pixels(tree.window, in: strip), from: palette.bg) < 40, "\(strip)")
            }
            #expect(abs(card.minX - 20) <= 1 && abs(card.maxX - 300) <= 1, "\(card)")
            // The minutes stay in the bars' accessibility.
            let monday = try #require(tree.elements().first { $0.label == "Monday" })
            #expect(monday.value == "70 minutes")
        }
    }

    @Test("at the largest non-accessibility size the captions are drawn in a room scaled with the text, nothing beside the title or outside the card")
    func weekCaptionsAtXXXLarge() async throws {
        #expect(AlmanacWeekCard.captionRoom(.xxxLarge) > AlmanacWeekCard.captionRoom(.large), "the room is not scaled")
        try await Self.withWeekCard(width: 393, dynamicType: .xxxLarge) { tree, palette in
            let monday = try #require(tree.elements().first { $0.label == "Monday" }).node.accessibilityFrame
            let font = ChromeFonts.monoUIFont(
                11, weight: .regular, traits: UITraitCollection(preferredContentSizeCategory: .extraExtraExtraLarge))
            let caption = CGRect(
                x: monday.minX, y: monday.minY - AlmanacWeekCard.captionSpacing - font.lineHeight,
                width: monday.width, height: font.lineHeight)
            #expect(Self.farthest(WordDetailTests.pixels(tree.window, in: caption), from: palette.bg2) > 80, "no caption in \(caption)")
            let title = try #require(tree.elements().first { $0.label == "THIS WEEK" }).node.accessibilityFrame
            let card = try Self.frame(tree, "almanac_week_chart")
            let beside = CGRect(x: title.maxX + 2, y: title.minY, width: card.maxX - 15 - title.maxX - 2, height: title.height)
            try #require(beside.width > 20, "\(title) in \(card)")
            #expect(Self.farthest(WordDetailTests.pixels(tree.window, in: beside), from: palette.bg2) < 40, "\(beside)")
        }
    }

    @Test("at the default text size each bar with minutes has its caption above it")
    func weekCaptionsAtDefaultSize() async throws {
        try await Self.withWeekCard(width: 393, dynamicType: .large) { tree, palette in
            let monday = try #require(tree.elements().first { $0.label == "Monday" }).node.accessibilityFrame
            let font = ChromeFonts.monoUIFont(11, weight: .regular, traits: UITraitCollection(preferredContentSizeCategory: .large))
            let caption = CGRect(
                x: monday.minX, y: monday.minY - AlmanacWeekCard.captionSpacing - font.lineHeight,
                width: monday.width, height: font.lineHeight)
            #expect(Self.farthest(WordDetailTests.pixels(tree.window, in: caption), from: palette.bg2) > 80, "\(caption)")
        }
    }

    // MARK: - Differs 10

    @MainActor @Observable final class Phase {
        var value: ScenePhase = .active
    }

    @Test("the scene becoming active refreshes the figures from the clock")
    func activeSceneRefreshes() async throws {
        let sessionRepository = FakeReadingSessionRepository()
        sessionRepository.seed(Self.sessions)
        let clock = ManualMillis(Self.now)
        let viewModel = AlmanacViewModel(
            sessions: sessionRepository, words: FakeSavedWordRepository(), now: { clock.now },
            calendar: { utcCalendar }, restartPause: {})
        let phase = Phase()
        let preferences = FakeReadingPreferences()
        let screen = AlmanacScreen(viewModel: viewModel, appearance: LiveAppearance(preferences: preferences))
        let host = UIHostingController(rootView: PhaseHost(phase: phase, screen: screen))
        try await HostedTree.host(host, size: Self.phone) { tree in
            await tree.settle { _ in tree.element("almanac_streak")?.label == "1 day streak" }
            try #require(tree.element("almanac_streak")?.label == "1 day streak")

            phase.value = .background
            await tree.settle(passes: 20)
            clock.now = Self.now + Self.day
            phase.value = .active

            await tree.settle { _ in tree.element("almanac_streak")?.label == "0 day streak" }
            #expect(tree.element("almanac_streak")?.label == "0 day streak")
        }
    }
}

/// The Almanac under a scene phase the test sets.
private struct PhaseHost: View {
    let phase: AlmanacScreenTests.Phase
    let screen: AlmanacScreen

    var body: some View {
        screen.environment(\.scenePhase, phase.value)
    }
}

import Foundation
import Testing
@testable import MirrolitCore

/// AlmanacViewModel.kt + AlmanacScreen.kt (Android has no test for them): the ranges, the figures of a
/// range at one instant, their strings and the empty state.
@Suite struct AlmanacFiguresTests {
    private typealias F = StatsFixtures

    /// 2026-12-21 12:00 UTC, a Monday.
    private static let now = F.utc(2026, 12, 21, 12, 0, 0)

    private static let sessions = [
        F.session(at: F.utc(2026, 12, 21, 9, 0, 0), seconds: 600),
        F.session(at: F.utc(2026, 12, 18, 10, 0, 0), seconds: 1200),
        F.session(at: F.utc(2026, 11, 30, 10, 0, 0), seconds: 1800),
        F.session(at: F.utc(2025, 6, 1, 10, 0, 0), seconds: 120),
    ]

    private static func figures(
        _ sessions: [ReadingSession], words: [SavedWord] = [], _ range: TimeRange
    ) -> AlmanacFigures {
        AlmanacFigures.make(sessions: sessions, words: words, range: range, now: now, calendar: F.calendar())
    }

    private static func figures(words: [SavedWord] = [], _ range: TimeRange) -> AlmanacFigures {
        figures(sessions, words: words, range)
    }

    @Test("the ranges' labels, windows and captions")
    func timeRanges() {
        #expect(TimeRange.allCases == [.week, .month, .year, .all])
        #expect(TimeRange.allCases.map(\.label) == ["Week", "Month", "Year", "All time"])
        #expect(TimeRange.allCases.map(\.daysBack) == [7, 30, 365, 3650])
        #expect(TimeRange.allCases.map(\.periodLabel) == ["this week", "this month", "this year", "all time"])
        #expect(
            TimeRange.allCases.map(\.minutesCaption) == ["of 180 this week", "this month", "this year", "all time"])
    }

    @Test("the week's figures")
    func week() {
        let week = Self.figures(.week)
        #expect(week.range == .week)
        #expect(week.rangeMinutes == 30)
        #expect(week.rangePages == 60)
        #expect(
            week.daily == [
                DailyMinutes(day: F.d(2026, 12, 18), minutes: 20), DailyMinutes(day: F.d(2026, 12, 21), minutes: 10),
            ])
        #expect(week.timeByBook == [BookMinutes(title: "T", minutes: 30)])
        #expect(week.timeByLang == [LangMinutes(lang: "en", minutes: 30)])
    }

    @Test("each range has its own window")
    func ranges() {
        #expect(Self.figures(.month).rangeMinutes == 60)
        #expect(Self.figures(.month).rangePages == 120)
        #expect(Self.figures(.year).rangeMinutes == 60)
        #expect(Self.figures(.all).rangeMinutes == 62)
        #expect(Self.figures(.all).timeByBook == [BookMinutes(title: "T", minutes: 62)])
    }

    @Test("the streak is over the last 365 days in every range")
    func streak() {
        for range in TimeRange.allCases {
            #expect(Self.figures(range).streak == StreakResult(current: 1, longest: 1), "\(range)")
        }
        // Ten days in a row: longer than the Week range, still the whole streak there.
        let tenDays = (0..<10).map { F.session(at: Self.now - Int64($0) * F.day, seconds: 60) }
        #expect(Self.figures(tenDays, .week).streak == StreakResult(current: 10, longest: 10))
    }

    @Test("words saved since the range's start")
    func words() {
        let words = [
            F.word(savedAt: Self.now - F.hour), F.word(savedAt: Self.now - 8 * F.day),
            F.word(savedAt: Self.now - 40 * F.day),
        ]
        #expect(Self.figures(words: words, .week).rangeWords == 1)
        #expect(Self.figures(words: words, .month).rangeWords == 2)
        #expect(Self.figures(words: words, .year).rangeWords == 3)
    }

    @Test("the stat blocks' strings")
    func strings() {
        let words = [F.word(savedAt: Self.now - F.hour)]
        let week = Self.figures(words: words, .week)
        #expect(week.minutesUnit == "30 minutes")
        #expect(week.pagesUnit == "60 pages")
        #expect(week.wordsUnit == "1 word")
        #expect(week.wordsCaption == "saved this week")
        #expect(week.longestText == "1 day")
        #expect(Self.figures(.all).wordsCaption == "saved all time")
        #expect(Self.figures(.all).wordsUnit == "0 words")

        let one = Self.figures([F.session(at: Self.now - F.hour, seconds: 60)], .week)
        #expect(one.minutesUnit == "1 minute")
        #expect(one.pagesUnit == "2 pages")

        let fiveDays = (0..<5).map { F.session(at: Self.now - Int64($0) * F.day, seconds: 60) }
        #expect(Self.figures(fiveDays, .week).longestText == "5 days")
    }

    @Test("no data: no sessions, a session under a minute, nothing in the range and no streak")
    func hasData() {
        #expect(!Self.figures([], .week).hasData)
        #expect(!Self.figures([F.session(at: Self.now - F.hour, seconds: 59)], .week).hasData)
        let old = [F.session(at: Self.now - 8 * F.day, seconds: 1800)]
        #expect(!Self.figures(old, .week).hasData)
        #expect(Self.figures(old, .month).hasData)
        #expect(Self.figures([F.session(at: Self.now - 3 * F.day, seconds: 60)], .week).hasData)
    }

    @Test("the week starts at midnight six calendar days before today")
    func windowEdge() {
        let edge = F.utc(2026, 12, 15, 0, 0, 0)
        #expect(Self.figures([F.session(at: edge, seconds: 120)], .week).rangeMinutes == 2)
        #expect(Self.figures([F.session(at: edge - 1, seconds: 120)], .week).rangeMinutes == 0)
    }

    @Test("the week chart and the heatmap count every session, whatever the range")
    func cardsFromEverySession() {
        let week = Self.figures(.week)
        // 2026-11-30 is outside the Week range but inside the heatmap's 26 weeks.
        #expect(week.heatmap.totalMinutes == 60)
        #expect(week.heatmap.activeDays == 3)
        #expect(week.week.bars.map(\.minutes) == [0, 0, 0, 20, 0, 0, 10])
        #expect(week.week == WeekChart.make(daily: Self.figures(.all).daily, today: F.d(2026, 12, 21)))
    }

    @Test("the empty figures")
    func empty() {
        let empty = AlmanacFigures.empty(.month)
        #expect(empty.range == .month)
        #expect(!empty.hasData)
        #expect(empty.streak == .none)
        #expect(empty.rangeMinutes == 0 && empty.rangePages == 0 && empty.rangeWords == 0)
        #expect(empty.daily.isEmpty && empty.timeByBook.isEmpty && empty.timeByLang.isEmpty)
    }
}

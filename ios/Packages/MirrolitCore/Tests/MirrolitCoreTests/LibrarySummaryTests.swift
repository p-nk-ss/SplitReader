import Foundation
import Testing
@testable import MirrolitCore

/// HomeViewModel.kt `statsFlow` + HomeSections.kt (GreetingBlock, StreakLabel, MinutesRatio, StreakBar,
/// HeroLastOpenedCard): the Library's summary.
@Suite struct LibrarySummaryTests {
    private typealias F = StatsFixtures

    /// 2026-12-21 12:00 UTC.
    private static let now = F.utc(2026, 12, 21, 12, 0, 0)

    private static func make(_ sessions: [ReadingSession], words: [SavedWord] = []) -> LibrarySummary {
        LibrarySummary.make(sessions: sessions, words: words, now: now, calendar: F.calendar())
    }

    private static func summary(streak: Int = 0, weekly: Int = 0, words: Int = 0, today: Int = 0) -> LibrarySummary {
        LibrarySummary(streakDays: streak, weeklyMinutes: weekly, savedWordsThisWeek: words, minutesToday: today)
    }

    @Test("the week's minutes, words and the streak")
    func make() {
        let sessions = [
            F.session(at: F.utc(2026, 12, 21, 9, 0, 0), seconds: 1200),
            F.session(at: F.utc(2026, 12, 20, 23, 50, 0), seconds: 600),
            F.session(at: F.utc(2026, 12, 18, 10, 0, 0), seconds: 600),
        ]
        let words = [F.word(savedAt: Self.now - F.day), F.word(savedAt: Self.now - 8 * F.day)]
        let summary = Self.make(sessions, words: words)
        #expect(summary.weeklyMinutes == 40)
        #expect(summary.savedWordsThisWeek == 1)
        #expect(summary.streakDays == 2)
        // Today since midnight: 09:00 only; yesterday 23:50 is yesterday's.
        #expect(summary.minutesToday == 20)
        #expect(summary.weeklyGoal == 180)
    }

    @Test("minutes today: each date floored on its own")
    func todayFlooredPerDate() {
        let sessions = [
            F.session(at: F.utc(2026, 12, 20, 23, 59, 0), seconds: 50),
            F.session(at: F.utc(2026, 12, 21, 0, 1, 0), seconds: 50),
        ]
        #expect(Self.make(sessions).minutesToday == 0)
    }

    @Test("the windows are calendar days: the week is today and the six days before, today since midnight")
    func windows() {
        let sessions = [
            F.session(at: F.utc(2026, 12, 15, 0, 0, 0), seconds: 120),
            F.session(at: F.utc(2026, 12, 15, 0, 0, 0) - 1, seconds: 600),
            F.session(at: F.utc(2026, 12, 21, 0, 0, 0), seconds: 180),
            F.session(at: F.utc(2026, 12, 21, 0, 0, 0) - 1, seconds: 240),
        ]
        let words = [
            F.word(savedAt: F.utc(2026, 12, 15, 0, 0, 0)), F.word(savedAt: F.utc(2026, 12, 15, 0, 0, 0) - 1),
        ]
        let summary = Self.make(sessions, words: words)
        #expect(summary.weeklyMinutes == 9)
        #expect(summary.minutesToday == 3)
        #expect(summary.savedWordsThisWeek == 1)
    }

    @Test("at 08:00 last night's session is not today's")
    func todayAtEight() {
        let zone = "Asia/Tokyo"
        let now = F.at(2026, 12, 21, 8, 0, in: zone)
        let sessions = [
            F.session(at: F.at(2026, 12, 20, 23, 30, in: zone), seconds: 1800),
            F.session(at: F.at(2026, 12, 21, 7, 0, in: zone), seconds: 300),
        ]
        let summary = LibrarySummary.make(sessions: sessions, words: [], now: now, calendar: F.calendar(zone))
        #expect(summary.minutesToday == 5)
        #expect(summary.todayLine == "+5 MIN TODAY")
        #expect(summary.weeklyMinutes == 35)
    }

    @Test("the empty summary")
    func empty() {
        #expect(LibrarySummary.empty == Self.summary())
        #expect(Self.make([]) == .empty)
    }

    @Test("the stats line")
    func statsLine() {
        #expect(Self.summary(weekly: 42, words: 3).statsLine == "42 minutes of reading this week · 3 words saved.")
        #expect(Self.summary(weekly: 1, words: 1).statsLine == "1 minute of reading this week · 1 word saved.")
        #expect(Self.summary(weekly: 0, words: 2).statsLine == "0 minutes of reading this week · 2 words saved.")
        #expect(Self.summary(weekly: 0, words: 0).statsLine == nil)
    }

    @Test("the streak label and its suffix")
    func streakLabel() {
        #expect(Self.summary(streak: 3).streakLabel == "3-day streak")
        #expect(Self.summary(streak: 3).streakSuffix == " · keep it warm")
        #expect(Self.summary(streak: 0).streakLabel == "Start your streak")
        #expect(Self.summary(streak: 0).streakSuffix == nil)
    }

    @Test("the ratio and today's line")
    func ratioAndToday() {
        #expect(Self.summary(weekly: 42).ratio == "42/180m")
        #expect(Self.summary(today: 12).todayLine == "+12 MIN TODAY")
        #expect(Self.summary(today: 0).todayLine == nil)
    }

    @Test("the streak bar: 6 … 0 days ago, today always lit")
    func streakBar() {
        let two = Self.summary(streak: 2).streakBar
        #expect(two.map(\.daysAgo) == [6, 5, 4, 3, 2, 1, 0])
        #expect(two.map(\.lit) == [false, false, false, false, false, true, true])
        #expect(two.map(\.isToday) == [false, false, false, false, false, false, true])
        #expect(Self.summary(streak: 0).streakBar.map(\.lit) == [false, false, false, false, false, false, true])
        #expect(Self.summary(streak: 9).streakBar.map(\.lit) == Array(repeating: true, count: 7))
    }
}

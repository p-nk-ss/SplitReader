import Foundation
import Testing
@testable import MirrolitCore

/// ReadingSessionDao.kt's three aggregates computed in Core (Phase 4D Differs 1 and 2), the rolling
/// windows and the words-saved count.
@Suite struct ReadingStatsTests {
    private typealias F = StatsFixtures

    private static let now = F.utc(2026, 12, 21, 12, 0, 0)
    private static let utc = F.calendar("UTC")

    private static func daily(_ sessions: [ReadingSession], since: Int64 = .min, zone: String = "UTC")
        -> [DailyMinutes]
    {
        ReadingStats.dailyMinutes(sessions, since: since, calendar: F.calendar(zone))
    }

    @Test("a window is now − daysBack × 24 h")
    func since() {
        #expect(ReadingStats.since(daysBack: 7, now: Self.now) == Self.now - 604_800_000)
        #expect(ReadingStats.since(daysBack: 1, now: Self.now) == Self.now - 86_400_000)
    }

    @Test("seconds are summed per day, then floored to minutes; a day under a minute is listed with 0")
    func perDayRounding() {
        let two = [
            F.session(at: F.utc(2026, 12, 20, 10, 0, 0), seconds: 59),
            F.session(at: F.utc(2026, 12, 20, 11, 0, 0), seconds: 59),
        ]
        #expect(Self.daily(two) == [DailyMinutes(day: F.d(2026, 12, 20), minutes: 1)])
        #expect(Self.daily([two[0]]) == [DailyMinutes(day: F.d(2026, 12, 20), minutes: 0)])
    }

    @Test("days are ordered by date")
    func orderedByDay() {
        let sessions = [
            F.session(at: F.utc(2026, 12, 19, 10, 0, 0), seconds: 120),
            F.session(at: F.utc(2026, 12, 21, 10, 0, 0), seconds: 180),
            F.session(at: F.utc(2026, 12, 18, 10, 0, 0), seconds: 60),
        ]
        #expect(
            Self.daily(sessions) == [
                DailyMinutes(day: F.d(2026, 12, 18), minutes: 1),
                DailyMinutes(day: F.d(2026, 12, 19), minutes: 2),
                DailyMinutes(day: F.d(2026, 12, 21), minutes: 3),
            ])
    }

    @Test("a session across midnight counts on its start day")
    func acrossMidnight() {
        let late = F.session(at: F.utc(2026, 12, 20, 23, 59, 50), seconds: 3600)
        #expect(Self.daily([late]) == [DailyMinutes(day: F.d(2026, 12, 20), minutes: 60)])
    }

    @Test("the window includes since and excludes since − 1")
    func sinceEdge() {
        let since = ReadingStats.since(daysBack: 7, now: Self.now)
        let atEdge = F.session(at: since, seconds: 120, title: "In", lang: "de")
        let before = F.session(at: since - 1, seconds: 600, title: "Out", lang: "fr")
        let sessions = [atEdge, before]

        #expect(Self.daily(sessions, since: since) == [DailyMinutes(day: F.d(2026, 12, 14), minutes: 2)])
        #expect(ReadingStats.timeByBook(sessions, since: since) == [BookMinutes(title: "In", minutes: 2)])
        #expect(ReadingStats.timeByLang(sessions, since: since) == [LangMinutes(lang: "de", minutes: 2)])
    }

    @Test("days follow the calendar's time zone, each day floored on its own")
    func timeZones() {
        let sessions = [
            F.session(at: F.utc(2026, 12, 20, 23, 30, 0), seconds: 50),
            F.session(at: F.utc(2026, 12, 21, 0, 30, 0), seconds: 50),
        ]
        #expect(
            Self.daily(sessions) == [
                DailyMinutes(day: F.d(2026, 12, 20), minutes: 0),
                DailyMinutes(day: F.d(2026, 12, 21), minutes: 0),
            ])
        #expect(Self.daily(sessions, zone: "Asia/Tokyo") == [DailyMinutes(day: F.d(2026, 12, 21), minutes: 1)])
    }

    @Test("a 25-hour day (America/New_York in November) is one day")
    func twentyFiveHourDay() throws {
        let zoneName = "America/New_York"
        let zone = TimeZone(identifier: zoneName)!
        let calendar = F.calendar(zoneName)
        // The first transition after 1 October: the end of daylight saving, the first Sunday of November.
        let start = Date(timeIntervalSince1970: TimeInterval(F.utc(2026, 10, 1, 0, 0, 0) / 1000))
        let transition = try #require(zone.nextDaylightSavingTimeTransition(after: start))
        try #require(!zone.isDaylightSavingTime(for: transition))
        let date = calendar.dateComponents([.year, .month, .day], from: transition)
        let (y, m, d) = (date.year!, date.month!, date.day!)
        let early = F.at(y, m, d, 0, 30, in: zoneName)
        let late = F.at(y, m, d, 23, 30, in: zoneName)
        try #require(late - early == 24 * F.hour)  // 23 wall-clock hours apart: the day has 25

        let sessions = [F.session(at: early, seconds: 60), F.session(at: late, seconds: 60)]
        #expect(Self.daily(sessions, zone: zoneName) == [DailyMinutes(day: F.d(y, m, d), minutes: 2)])
    }

    @Test("a skipped day (Pacific/Apia, 2011-12-30) is not invented")
    func skippedDay() {
        let zone = "Pacific/Apia"
        let sessions = [
            F.session(at: F.at(2011, 12, 29, 12, 0, in: zone), seconds: 60),
            F.session(at: F.at(2011, 12, 31, 12, 0, in: zone), seconds: 120),
        ]
        #expect(
            Self.daily(sessions, zone: zone) == [
                DailyMinutes(day: F.d(2011, 12, 29), minutes: 1),
                DailyMinutes(day: F.d(2011, 12, 31), minutes: 2),
            ])
    }

    // MARK: - timeByBook

    @Test("the first 8 books by minutes")
    func topEight() {
        let sessions = [3, 7, 1, 9, 5, 2, 8, 4, 6].map { n in
            F.session(at: Self.now - Int64(n) * F.hour, seconds: n * 60, title: "Book \(n)")
        }
        #expect(
            ReadingStats.timeByBook(sessions, since: .min)
                == (2...9).reversed().map { BookMinutes(title: "Book \($0)", minutes: $0) })
    }

    @Test("a tie at the 8th place keeps the title that sorts first by scalars (Differs 2)")
    func tieAtEighth() {
        var sessions = (6...12).map { n in F.session(at: Self.now, seconds: n * 60, title: "Book \(n)") }
        // "a" sorts after "B" by scalars (a locale-aware order puts "a" first).
        sessions.append(F.session(at: Self.now, seconds: 300, title: "a"))
        sessions.append(F.session(at: Self.now, seconds: 300, title: "B"))
        let top = ReadingStats.timeByBook(sessions, since: .min)
        #expect(top.count == 8)
        #expect(top.last == BookMinutes(title: "B", minutes: 5))
        #expect(top.first == BookMinutes(title: "Book 12", minutes: 12))
    }

    @Test("one title from two books is one row")
    func oneTitleTwoBooks() {
        let sessions = [
            F.session(at: Self.now, seconds: 120, title: "T", uri: "k1"),
            F.session(at: Self.now, seconds: 180, title: "T", uri: "k2"),
        ]
        #expect(ReadingStats.timeByBook(sessions, since: .min) == [BookMinutes(title: "T", minutes: 5)])
    }

    @Test("Café NFC and NFD are two rows")
    func exactTitles() {
        let sessions = [
            F.session(at: Self.now, seconds: 180, title: "Caf\u{E9}"),
            F.session(at: Self.now, seconds: 120, title: "Cafe\u{301}"),
        ]
        let rows = ReadingStats.timeByBook(sessions, since: .min)
        #expect(rows.count == 2)
        #expect(rows.map { Array($0.title.unicodeScalars) } == [
            Array("Caf\u{E9}".unicodeScalars), Array("Cafe\u{301}".unicodeScalars),
        ])
        #expect(rows.map(\.minutes) == [3, 2])
    }

    @Test("a book under a minute is listed with 0")
    func bookUnderAMinute() {
        #expect(
            ReadingStats.timeByBook([F.session(at: Self.now, seconds: 30, title: "Short")], since: .min)
                == [BookMinutes(title: "Short", minutes: 0)])
    }

    // MARK: - timeByLang

    @Test("languages by exact code, ordered by code")
    func languages() {
        let sessions = [
            F.session(at: Self.now, seconds: 120, lang: "en"),
            F.session(at: Self.now, seconds: 30, lang: "de"),
            F.session(at: Self.now, seconds: 60, lang: "und"),
        ]
        #expect(
            ReadingStats.timeByLang(sessions, since: .min) == [
                LangMinutes(lang: "de", minutes: 0), LangMinutes(lang: "en", minutes: 2),
                LangMinutes(lang: "und", minutes: 1),
            ])
    }

    // MARK: - savedWords

    @Test("words saved since the window's start, inclusive")
    func savedWords() {
        let since = ReadingStats.since(daysBack: 7, now: Self.now)
        let words = [F.word(savedAt: since - 1), F.word(savedAt: since), F.word(savedAt: Self.now)]
        #expect(ReadingStats.savedWords(words, since: since) == 2)
    }
}

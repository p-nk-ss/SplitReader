import Foundation
import Testing
@testable import MirrolitCore

/// ReadingSessionDao.kt's three aggregates computed in Core (Phase 4D Differs 1 and 2), the calendar-day
/// windows and the words-saved count.
@Suite struct ReadingStatsTests {
    private typealias F = StatsFixtures

    private static let now = F.utc(2026, 12, 21, 12, 0, 0)
    private static let utc = F.calendar("UTC")

    private static func daily(_ sessions: [ReadingSession], since: StatsWindow? = nil, zone: String = "UTC")
        -> [DailyMinutes]
    {
        ReadingStats.dailyMinutes(sessions, since: since ?? .everyDay(F.calendar(zone)))
    }

    private static func window(_ daysBack: Int, now: Int64 = now, zone: String = "UTC") -> StatsWindow {
        ReadingStats.since(daysBack: daysBack, now: now, calendar: F.calendar(zone))
    }

    @Test("a window is today and the daysBack − 1 calendar days before")
    func since() {
        #expect(Self.window(1).firstDay == F.d(2026, 12, 21))
        #expect(Self.window(7).firstDay == F.d(2026, 12, 15))
        #expect(Self.window(30).firstDay == F.d(2026, 11, 22))
        #expect(Self.window(365).firstDay == F.d(2025, 12, 22))
        #expect(Self.window(0).firstDay == F.d(2026, 12, 22))
        #expect(StatsWindow.everyDay(Self.utc).firstDay == nil)
        // Today is read in the calendar's zone: 12:00 UTC is already 22 December in Kiritimati (+14).
        #expect(Self.window(1, zone: "Pacific/Kiritimati").firstDay == F.d(2026, 12, 22))
        #expect(Self.window(1, zone: "Pacific/Pago_Pago").firstDay == F.d(2026, 12, 21))
    }

    @Test("the repository bound is earlier than the first day's first instant in any zone")
    func queryBound() {
        for zone in ["Pacific/Kiritimati", "UTC", "Pacific/Pago_Pago", "Etc/GMT+12", "Asia/Kolkata"] {
            let window = Self.window(7, zone: zone)
            let first = window.firstDay!
            let midnight = F.at(first.year, first.month, first.day, 0, 0, in: zone)
            #expect(window.queryBound <= midnight, "\(zone)")
            #expect(midnight - window.queryBound <= 2 * F.day, "\(zone)")
        }
        #expect(StatsWindow.everyDay(Self.utc).queryBound == .min)
    }

    @Test("today starts at local midnight: at 08:00 last night's session is not today's")
    func todayIsSinceMidnight() {
        let zone = "Europe/Berlin"
        let now = F.at(2026, 12, 21, 8, 0, in: zone)
        let lastNight = F.session(at: F.at(2026, 12, 20, 23, 0, in: zone), seconds: 600, title: "Night")
        let thisMorning = F.session(at: F.at(2026, 12, 21, 0, 0, in: zone), seconds: 120, title: "Morning")
        let today = Self.window(1, now: now, zone: zone)
        #expect(Self.daily([lastNight, thisMorning], since: today, zone: zone)
            == [DailyMinutes(day: F.d(2026, 12, 21), minutes: 2)])
        #expect(ReadingStats.timeByBook([lastNight, thisMorning], since: today) == [BookMinutes(title: "Morning", minutes: 2)])
        // The week holds last night: 20 December is one of the seven days.
        #expect(Self.daily([lastNight], since: Self.window(7, now: now, zone: zone), zone: zone)
            == [DailyMinutes(day: F.d(2026, 12, 20), minutes: 10)])
    }

    @Test("a session that runs an hour past midnight counts wholly on its start day, not in the next day's today")
    func sessionOverMidnightInToday() {
        let zone = "Europe/Berlin"
        // 23:30 → 01:00: 5400 s, 3600 s of it after 00:00.
        let over = F.session(at: F.at(2026, 12, 20, 23, 30, in: zone), seconds: 5400, title: "Over")
        let now = F.at(2026, 12, 21, 2, 0, in: zone)
        let today = Self.window(1, now: now, zone: zone)
        #expect(Self.daily([over], since: today, zone: zone) == [])
        #expect(ReadingStats.timeByBook([over], since: today) == [])
        #expect(Self.daily([over], since: Self.window(2, now: now, zone: zone), zone: zone)
            == [DailyMinutes(day: F.d(2026, 12, 20), minutes: 90)])
        let summary = LibrarySummary.make(sessions: [over], words: [], now: now, calendar: F.calendar(zone))
        #expect(summary.minutesToday == 0)
        #expect(summary.weeklyMinutes == 90)
    }

    @Test("daylight saving starting at midnight (Santiago, Cairo): the window starts at that day's first instant")
    func daylightSavingAtMidnight() throws {
        for zoneName in ["America/Santiago", "Africa/Cairo"] {
            let zone = TimeZone(identifier: zoneName)!
            let calendar = F.calendar(zoneName)
            // The first transition into daylight saving after 1 January 2026.
            var cursor = Date(timeIntervalSince1970: TimeInterval(F.utc(2026, 1, 1, 0, 0, 0) / 1000))
            var transition: Date?
            while transition == nil {
                let next = try #require(zone.nextDaylightSavingTimeTransition(after: cursor))
                if zone.isDaylightSavingTime(for: next) { transition = next } else { cursor = next }
            }
            let dstStart = try #require(transition)
            let c = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: dstStart)
            // The day starts at 01:00: there is no midnight.
            try #require(c.hour == 1 && c.minute == 0, "\(zoneName)")
            let first = F.d(c.year!, c.month!, c.day!)
            let firstInstant = F.millis(dstStart)
            // A week whose first day is the transition day: now = six days later, 08:00.
            let sixLater = first.adding(days: 6)
            let now = F.at(sixLater.year, sixLater.month, sixLater.day, 8, 0, in: zoneName)
            let week = Self.window(7, now: now, zone: zoneName)
            #expect(week.firstDay == first, "\(zoneName)")
            let atFirst = F.session(at: firstInstant, seconds: 120, title: "In")
            let justBefore = F.session(at: firstInstant - 1, seconds: 600, title: "Out")
            #expect(ReadingStats.timeByBook([atFirst, justBefore], since: week) == [BookMinutes(title: "In", minutes: 2)],
                    "\(zoneName)")
            #expect(Self.daily([atFirst, justBefore], since: week, zone: zoneName)
                == [DailyMinutes(day: first, minutes: 2)], "\(zoneName)")
            #expect(week.queryBound <= firstInstant, "\(zoneName)")
        }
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

    @Test("the window includes its first day's midnight and excludes the instant before")
    func sinceEdge() {
        let since = Self.window(7)
        let edge = F.utc(2026, 12, 15, 0, 0, 0)
        let atEdge = F.session(at: edge, seconds: 120, title: "In", lang: "de")
        let before = F.session(at: edge - 1, seconds: 600, title: "Out", lang: "fr")
        let sessions = [atEdge, before]

        #expect(Self.daily(sessions, since: since) == [DailyMinutes(day: F.d(2026, 12, 15), minutes: 2)])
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
            ReadingStats.timeByBook(sessions, since: .everyDay(Self.utc))
                == (2...9).reversed().map { BookMinutes(title: "Book \($0)", minutes: $0) })
    }

    @Test("a tie at the 8th place keeps the title that sorts first by scalars (Differs 2)")
    func tieAtEighth() {
        var sessions = (6...12).map { n in F.session(at: Self.now, seconds: n * 60, title: "Book \(n)") }
        // "a" sorts after "B" by scalars (a locale-aware order puts "a" first).
        sessions.append(F.session(at: Self.now, seconds: 300, title: "a"))
        sessions.append(F.session(at: Self.now, seconds: 300, title: "B"))
        let top = ReadingStats.timeByBook(sessions, since: .everyDay(Self.utc))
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
        #expect(ReadingStats.timeByBook(sessions, since: .everyDay(Self.utc)) == [BookMinutes(title: "T", minutes: 5)])
    }

    @Test("Café NFC and NFD are two rows")
    func exactTitles() {
        let sessions = [
            F.session(at: Self.now, seconds: 180, title: "Caf\u{E9}"),
            F.session(at: Self.now, seconds: 120, title: "Cafe\u{301}"),
        ]
        let rows = ReadingStats.timeByBook(sessions, since: .everyDay(Self.utc))
        #expect(rows.count == 2)
        #expect(rows.map { Array($0.title.unicodeScalars) } == [
            Array("Caf\u{E9}".unicodeScalars), Array("Cafe\u{301}".unicodeScalars),
        ])
        #expect(rows.map(\.minutes) == [3, 2])
    }

    @Test("a book under a minute is listed with 0")
    func bookUnderAMinute() {
        #expect(
            ReadingStats.timeByBook([F.session(at: Self.now, seconds: 30, title: "Short")], since: .everyDay(Self.utc))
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
            ReadingStats.timeByLang(sessions, since: .everyDay(Self.utc)) == [
                LangMinutes(lang: "de", minutes: 0), LangMinutes(lang: "en", minutes: 2),
                LangMinutes(lang: "und", minutes: 1),
            ])
    }

    // MARK: - savedWords

    @Test("words saved on the window's days, its first midnight included")
    func savedWords() {
        let edge = F.utc(2026, 12, 15, 0, 0, 0)
        let words = [F.word(savedAt: edge - 1), F.word(savedAt: edge), F.word(savedAt: Self.now)]
        #expect(ReadingStats.savedWords(words, since: Self.window(7)) == 2)
    }
}

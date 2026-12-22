import Foundation
import Testing
@testable import MirrolitCore

/// `ReadingDay`: Kotlin's `LocalDate` / DailyMinutes.day, the date of an instant in a calendar's time zone,
/// and day arithmetic that never goes through `startOfDay`.
@Suite struct ReadingDayTests {
    private typealias F = StatsFixtures

    @Test("an instant's date is read in the calendar's time zone")
    func timeZones() {
        let instant = F.utc(2026, 12, 20, 23, 30, 0)
        #expect(ReadingDay(epochMillis: instant, calendar: F.calendar("UTC")) == F.d(2026, 12, 20))
        #expect(ReadingDay(epochMillis: instant, calendar: F.calendar("Asia/Tokyo")) == F.d(2026, 12, 21))
        #expect(ReadingDay(epochMillis: instant, calendar: F.calendar("America/Los_Angeles")) == F.d(2026, 12, 20))
        // Four hours later: still the 20th in Los Angeles (19:30), already the 21st in UTC.
        let later = F.utc(2026, 12, 21, 3, 30, 0)
        #expect(ReadingDay(epochMillis: later, calendar: F.calendar("UTC")) == F.d(2026, 12, 21))
        #expect(ReadingDay(epochMillis: later, calendar: F.calendar("America/Los_Angeles")) == F.d(2026, 12, 20))
    }

    /// ReadingSessionMapperTest.kt `statsRow_mapsToDomainFields`: the day text and the minutes.
    @Test("statsRow_mapsToDomainFields")
    func statsRow_mapsToDomainFields() {
        let d = DailyMinutes(day: F.d(2026, 7, 18), minutes: 42)
        #expect(d.day.text == "2026-07-18")
        #expect(d.day.description == "2026-07-18")
        #expect(d.minutes == 42)
    }

    @Test("adding days crosses a year's end and 29 February")
    func adding() {
        #expect(F.d(2026, 12, 31).adding(days: 1) == F.d(2027, 1, 1))
        #expect(F.d(2028, 2, 28).adding(days: 1) == F.d(2028, 2, 29))
        #expect(F.d(2027, 3, 1).adding(days: -1) == F.d(2027, 2, 28))
    }

    @Test("days are ordered by date")
    func ordered() {
        #expect(F.d(2026, 12, 31) < F.d(2027, 1, 1))
        #expect(F.d(2026, 11, 30) < F.d(2026, 12, 1))
        #expect(!(F.d(2026, 12, 1) < F.d(2026, 12, 1)))
    }

    @Test("the weekday is 1 for Sunday … 7 for Saturday")
    func weekday() {
        #expect(F.d(2026, 12, 21).weekday == 2)
        #expect(F.d(2026, 12, 20).weekday == 1)
        #expect(F.d(2026, 12, 26).weekday == 7)
    }

    @Test("a Buddhist calendar gives the Gregorian date")
    func buddhist() {
        var buddhist = Calendar(identifier: .buddhist)
        buddhist.timeZone = TimeZone(identifier: "UTC")!
        let instant = F.utc(2026, 12, 20, 10, 0, 0)
        #expect(ReadingDay(epochMillis: instant, calendar: buddhist) == F.d(2026, 12, 20))
    }

    @Test("a day whose midnight does not exist (America/Santiago) is one day, none skipped or doubled")
    func dayWithoutMidnight() throws {
        let zone = TimeZone(identifier: "America/Santiago")!
        let calendar = F.calendar("America/Santiago")
        // The next start of daylight saving after 2026-07-01: clocks go from 00:00 to 01:00.
        var search = Date(timeIntervalSince1970: TimeInterval(F.utc(2026, 7, 1, 0, 0, 0) / 1000))
        var transition = try #require(zone.nextDaylightSavingTimeTransition(after: search))
        while !zone.isDaylightSavingTime(for: transition) {
            search = transition
            transition = try #require(zone.nextDaylightSavingTimeTransition(after: search))
        }
        let local = calendar.dateComponents([.hour, .minute], from: transition)
        try #require(local.hour == 1 && local.minute == 0)

        let t = F.millis(transition)
        let thatDay = ReadingDay(epochMillis: t + 30 * 60_000, calendar: calendar)  // 01:30 local
        let dayBefore = ReadingDay(epochMillis: t - 30 * 60_000, calendar: calendar)  // 23:30 the evening before
        #expect(ReadingDay(epochMillis: t, calendar: calendar) == thatDay)
        #expect(dayBefore != thatDay)
        #expect(dayBefore.adding(days: 1) == thatDay)
        #expect(thatDay.adding(days: -1) == dayBefore)
    }
}

import Foundation

/// A calendar date: Kotlin's `LocalDate` / DailyMinutes.day "yyyy-MM-dd". Gregorian components, whatever
/// calendar the device uses; the calendar given only decides the time zone.
///
/// Day arithmetic is done on day numbers (days since 1970-01-01, proleptic Gregorian) — the same as
/// putting the date at noon UTC and adding whole days — never through `startOfDay`, which is 01:00
/// where daylight saving starts at midnight (Santiago, Cairo).
public struct ReadingDay: Hashable, Comparable, Sendable, CustomStringConvertible {
    public let year: Int, month: Int, day: Int

    public init(year: Int, month: Int, day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }

    /// The date of `epochMillis` in `calendar.timeZone` (a Gregorian calendar in that zone reads the components).
    public init(epochMillis: Int64, calendar: Calendar) {
        self.init(epochMillis: epochMillis, gregorian: Self.gregorian(in: calendar.timeZone))
    }

    /// The Gregorian calendar in `timeZone` that reads an instant's components (built once per batch
    /// by `ReadingStats.dailyMinutes`).
    static func gregorian(in timeZone: TimeZone) -> Calendar {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = timeZone
        return gregorian
    }

    /// The date of `epochMillis` read by `gregorian` (from `gregorian(in:)`).
    init(epochMillis: Int64, gregorian: Calendar) {
        let date = Date(timeIntervalSince1970: TimeInterval(epochMillis) / 1000)
        let c = gregorian.dateComponents([.era, .year, .month, .day], from: date)
        let year = c.year ?? 1970
        // Before the common era Foundation counts years up from 1 BC; LocalDate's year 0 is 1 BC.
        self.init(year: c.era == 0 ? 1 - year : year, month: c.month ?? 1, day: c.day ?? 1)
    }

    /// "yyyy-MM-dd", zero-padded.
    public var text: String {
        func pad(_ n: Int, _ width: Int) -> String {
            let digits = String(abs(n))
            return (n < 0 ? "-" : "") + String(repeating: "0", count: max(0, width - digits.count)) + digits
        }
        return "\(pad(year, 4))-\(pad(month, 2))-\(pad(day, 2))"
    }

    public var description: String { text }

    /// LocalDate.plusDays: `days` later (negative: earlier), proleptic Gregorian.
    public func adding(days: Int) -> ReadingDay {
        ReadingDay(dayNumber: dayNumber + days)
    }

    /// 1 = Sunday … 7 = Saturday.
    public var weekday: Int {
        // 1970-01-01 was a Thursday (5).
        let r = (dayNumber + 4) % 7
        return (r < 0 ? r + 7 : r) + 1
    }

    public static func < (lhs: ReadingDay, rhs: ReadingDay) -> Bool {
        (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
    }

    // MARK: - Day numbers (H. Hinnant's days_from_civil / civil_from_days)

    /// Days since 1970-01-01.
    var dayNumber: Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let mp = (month + 9) % 12
        let doy = (153 * mp + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    init(dayNumber: Int) {
        let z = dayNumber + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp < 10 ? mp + 3 : mp - 9
        let y = yoe + era * 400 + (m <= 2 ? 1 : 0)
        self.init(year: y, month: m, day: d)
    }
}

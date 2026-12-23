import Foundation
@testable import MirrolitCore

/// Shared builders for the statistics tests: Gregorian calendars in named zones, wall-clock instants,
/// sessions and saved words.
enum StatsFixtures {
    static let hour: Int64 = 3_600_000
    static let day: Int64 = 86_400_000

    /// A Gregorian calendar in `zone`.
    static func calendar(_ zone: String = "UTC") -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    /// The instant of a wall-clock time in `zone`, in epoch milliseconds.
    static func at(
        _ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int, _ second: Int = 0, in zone: String
    ) -> Int64 {
        let components = DateComponents(
            year: year, month: month, day: day, hour: hour, minute: minute, second: second)
        let date = calendar(zone).date(from: components)!
        return millis(date)
    }

    /// The instant of a UTC wall-clock time, in epoch milliseconds.
    static func utc(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int, _ second: Int) -> Int64 {
        at(year, month, day, hour, minute, second, in: "UTC")
    }

    static func millis(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1000).rounded()) }

    static func session(
        at startedAt: Int64, seconds: Int, title: String = "T", lang: String = "en", uri: String? = "k"
    ) -> ReadingSession {
        ReadingSession(
            bookUri: uri, bookTitle: title, sourceLang: lang, startedAt: startedAt,
            endedAt: startedAt + Int64(seconds) * 1000, durationSeconds: seconds, paragraphsRead: 0)
    }

    static func word(savedAt: Int64, _ text: String = "w") -> SavedWord {
        SavedWord(
            word: text, sourceLang: "en", targetLang: "de", translation: "t", bookUri: "k", bookTitle: "T",
            chapterIndex: 0, paragraphIndex: 0, contextSnippet: "", savedAt: savedAt)
    }

    static func d(_ year: Int, _ month: Int, _ day: Int) -> ReadingDay { ReadingDay(year: year, month: month, day: day) }
}

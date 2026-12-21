import Foundation
import Testing
@testable import MirrolitCore

/// The Words list's rules besides the rows (WordsMasterPane.kt, WordsDetailPane.kt:536-547, Plural.kt),
/// with the user's answers of 2026-12-19: date groups by calendar days, and "no match".
@Suite struct SavedWordListTests {

    private static let hour: Int64 = 3_600_000
    private static let day: Int64 = 86_400_000
    /// 2026-12-18 12:00 UTC.
    private static let now: Int64 = 1_797_595_200_000
    private static let utc = TimeZone(identifier: "UTC")!

    /// A Gregorian calendar in `timeZone` (the app passes the device's current calendar).
    private static func calendar(_ timeZone: TimeZone = utc) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    /// The instant of a wall-clock time in `zone`, in epoch milliseconds.
    private static func at(
        _ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int, ms: Int64 = 0, in zone: String = "UTC"
    ) -> Int64 {
        let timeZone = TimeZone(identifier: zone)!
        let components = DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)
        let date = calendar(timeZone).date(from: components)!
        return Int64((date.timeIntervalSince1970 * 1000).rounded()) + ms
    }

    private static func label(_ savedAt: Int64, now: Int64 = now, in zone: String = "UTC") -> String {
        SavedWordList.relativeDate(savedAt, now: now, calendar: calendar(TimeZone(identifier: zone)!))
    }

    private static func label(ago: Int64) -> String {
        SavedWordList.relativeDate(now - ago, now: now, calendar: calendar())
    }

    private static func word(_ text: String, lang: String = "en", savedAt: Int64 = 0) -> SavedWord {
        SavedWord(
            word: text, sourceLang: lang, targetLang: "de", translation: "t", bookUri: nil, bookTitle: "B",
            chapterIndex: 0, paragraphIndex: 0, contextSnippet: "", savedAt: savedAt
        )
    }

    @Test("Today and Yesterday change at midnight, 1 ms either side, not after 24 hours")
    func bothSidesOfMidnight() {
        #expect(Self.label(Self.at(2026, 12, 18, 0, 0)) == "Today")
        #expect(Self.label(Self.at(2026, 12, 18, 0, 0, ms: -1)) == "Yesterday")
        #expect(Self.label(Self.at(2026, 12, 17, 0, 0)) == "Yesterday")
        #expect(Self.label(Self.at(2026, 12, 17, 0, 0, ms: -1)) == "2 days ago")
    }

    @Test("a word saved at 23:00 reads Yesterday at 08:00 the next morning, in a zone other than UTC")
    func elevenAtNight() {
        let savedAt = Self.at(2026, 12, 17, 23, 0, in: "Europe/Berlin")
        let morning = Self.at(2026, 12, 18, 8, 0, in: "Europe/Berlin")
        #expect(Self.label(savedAt, now: morning, in: "Europe/Berlin") == "Yesterday")
        #expect(Self.label(savedAt, now: Self.at(2026, 12, 17, 23, 59, in: "Europe/Berlin"), in: "Europe/Berlin") == "Today")
    }

    @Test("the days are counted in the calendar's time zone: the same instants read differently in Tokyo")
    func dayInTheCalendarsZone() {
        // 2026-12-17 20:00 UTC is already the 18th, 05:00 in Tokyo; now is the 18th, 21:00 in Tokyo.
        let savedAt = Self.at(2026, 12, 17, 20, 0)
        #expect(Self.label(savedAt) == "Yesterday")
        #expect(Self.label(savedAt, in: "Asia/Tokyo") == "Today")
        // 2026-12-18 01:00 UTC is still the 17th, 17:00 in Los Angeles; now is the 18th, 04:00 there.
        let early = Self.at(2026, 12, 18, 1, 0)
        #expect(Self.label(early) == "Today")
        #expect(Self.label(early, in: "America/Los_Angeles") == "Yesterday")
    }

    @Test("a daylight-saving day is one calendar day, 23 or 25 hours long")
    func daylightSavingDays() {
        let zone = "America/New_York"
        // Spring forward, 2026-03-08 (23 hours): 24 hours after Saturday 23:30 is Monday 00:30.
        #expect(Self.label(Self.at(2026, 3, 7, 23, 30, in: zone), now: Self.at(2026, 3, 9, 0, 30, in: zone), in: zone)
            == "2 days ago")
        #expect(Self.label(Self.at(2026, 3, 8, 0, 30, in: zone), now: Self.at(2026, 3, 8, 23, 30, in: zone), in: zone)
            == "Today")
        // Fall back, 2026-11-01 (25 hours): 00:10 to 23:50 is 24 h 40 min, the same day.
        #expect(Self.label(Self.at(2026, 11, 1, 0, 10, in: zone), now: Self.at(2026, 11, 1, 23, 50, in: zone), in: zone)
            == "Today")
        #expect(Self.label(Self.at(2026, 10, 31, 23, 50, in: zone), now: Self.at(2026, 11, 1, 23, 50, in: zone), in: zone)
            == "Yesterday")
        // A week across spring forward is seven calendar days, under 7 × 24 hours.
        #expect(Self.label(Self.at(2026, 3, 2, 0, 30, in: zone), now: Self.at(2026, 3, 9, 0, 0, in: zone), in: zone)
            == "1 week ago")
    }

    @Test("a day whose midnight does not exist (daylight saving starts at 00:00) is still one day",
          arguments: [("Africa/Cairo", 4, 24), ("America/Santiago", 9, 6)])
    func dayWithoutMidnight(_ zone: String, _ month: Int, _ day: Int) {
        // Saved at 10:00 on the day that starts at 01:00; now 09:00 the next day, then three days on.
        let savedAt = Self.at(2026, month, day, 10, 0, in: zone)
        #expect(Self.label(savedAt, now: Self.at(2026, month, day + 1, 9, 0, in: zone), in: zone) == "Yesterday")
        #expect(Self.label(savedAt, now: Self.at(2026, month, day + 3, 9, 0, in: zone), in: zone) == "3 days ago")
        // Saved the day before, now on that day.
        #expect(Self.label(Self.at(2026, month, day - 1, 22, 0, in: zone), now: savedAt, in: zone) == "Yesterday")
    }

    @Test("two to six calendar days read N days ago")
    func daysAgo() {
        #expect(Self.label(ago: 2 * Self.day) == "2 days ago")
        #expect(Self.label(ago: 6 * Self.day) == "6 days ago")
        // 6 days and 2 minutes, across seven midnights.
        #expect(Self.label(Self.at(2026, 12, 11, 23, 59), now: Self.at(2026, 12, 18, 0, 1)) == "1 week ago")
        #expect(Self.label(Self.at(2026, 12, 12, 0, 0), now: Self.at(2026, 12, 18, 23, 59)) == "6 days ago")
    }

    @Test("seven to 29 calendar days read in weeks, 1 week ago singular (Differs 4)")
    func weeksAgo() {
        #expect(Self.label(ago: 7 * Self.day) == "1 week ago")
        #expect(Self.label(ago: 13 * Self.day) == "1 week ago")
        #expect(Self.label(ago: 14 * Self.day) == "2 weeks ago")
        #expect(Self.label(ago: 29 * Self.day) == "4 weeks ago")
        #expect(Self.label(Self.at(2026, 11, 19, 0, 0), now: Self.at(2026, 12, 18, 23, 59)) == "4 weeks ago")
    }

    @Test("30 calendar days and more read as the save's month, in another year too")
    func monthLabel() {
        #expect(Self.label(ago: 30 * Self.day) == "Nov 2026")
        #expect(Self.label(ago: 400 * Self.day) == "Nov 2025")
        // 29 days and 2 minutes, across thirty midnights.
        #expect(Self.label(Self.at(2026, 11, 18, 23, 59), now: Self.at(2026, 12, 18, 0, 1)) == "Nov 2026")
    }

    @Test("a save time in the future reads Today, on a later day too (Differs 4)")
    func futureSave() {
        #expect(Self.label(ago: -3 * Self.day) == "Today")
        #expect(Self.label(ago: -1) == "Today")
        #expect(Self.label(Self.at(2026, 12, 19, 0, 30)) == "Today")
    }

    @Test("an absurd save time never traps: far past is a month label, far future Today")
    func extremeSaveTimes() {
        // now - Int64.min overflows; the label is the month of that instant, whatever ICU prints.
        let farPast = SavedWordList.relativeDate(Int64.min, now: Self.now, calendar: Self.calendar())
        #expect(!["Today", "Yesterday"].contains(farPast) && !farPast.hasSuffix(" ago"))
        #expect(SavedWordList.relativeDate(Int64.max, now: Self.now, calendar: Self.calendar()) == "Today")
        #expect(SavedWordList.relativeDate(Int64.max, now: Int64.min, calendar: Self.calendar()) == "Today")
    }

    @Test("the month label is in the calendar's time zone, east and west of UTC at a month's edge")
    func timeZoneAtMonthEdge() {
        // 2026-11-01 02:00 UTC: still October in Los Angeles.
        let savedAt: Int64 = 1_793_498_400_000
        let now = savedAt + 45 * Self.day
        #expect(Self.label(savedAt, now: now) == "Nov 2026")
        #expect(Self.label(savedAt, now: now, in: "America/Los_Angeles") == "Oct 2026")
        // 2026-10-31 22:00 UTC: already November in Tokyo.
        let lateOctober = savedAt - 4 * Self.hour
        #expect(Self.label(lateOctober, now: now) == "Oct 2026")
        #expect(Self.label(lateOctober, now: now, in: "Asia/Tokyo") == "Nov 2026")
    }

    @Test("groups in first-appearance order, words in input order")
    func groupsInOrder() {
        let words = [
            Self.word("a", savedAt: Self.now - Self.hour),
            Self.word("b", savedAt: Self.now - 2 * Self.hour),
            Self.word("c", savedAt: Self.now - 30 * Self.hour),
            Self.word("d", savedAt: Self.now - 3 * Self.day),
            Self.word("e", savedAt: Self.now - 3 * Self.day - Self.hour),
        ]
        let groups = SavedWordList.groups(words, now: Self.now, calendar: Self.calendar())
        #expect(groups.map(\.label) == ["Today", "Yesterday", "3 days ago"])
        #expect(groups.map { $0.words.map(\.word) } == [["a", "b"], ["c"], ["d", "e"]])
    }

    @Test("groups follow the calendar: 13 hours ago is Yesterday when midnight lies between")
    func groupsByCalendarDay() {
        let words = [
            Self.word("a", savedAt: Self.at(2026, 12, 18, 0, 5)),
            Self.word("b", savedAt: Self.at(2026, 12, 17, 23, 0)),
        ]
        let groups = SavedWordList.groups(words, now: Self.now, calendar: Self.calendar())
        #expect(groups.map(\.label) == ["Today", "Yesterday"])
    }

    @Test("a label that comes back joins its first group (Kotlin groupBy)")
    func groupsLabelComesBack() {
        let words = [
            Self.word("a", savedAt: Self.now - Self.hour),
            Self.word("b", savedAt: Self.now - 30 * Self.hour),
            Self.word("c", savedAt: Self.now - 2 * Self.hour),
        ]
        let groups = SavedWordList.groups(words, now: Self.now, calendar: Self.calendar())
        #expect(groups.map(\.label) == ["Today", "Yesterday"])
        #expect(groups.map { $0.words.map(\.word) } == [["a", "c"], ["b"]])
    }

    @Test("an empty list has no groups")
    func groupsEmpty() {
        #expect(SavedWordList.groups([], now: Self.now, calendar: Self.calendar()).isEmpty)
    }

    @Test("the count line is plural unless 1")
    func countText() {
        #expect(SavedWordList.countText(0) == "0 saved words")
        #expect(SavedWordList.countText(1) == "1 saved word")
        #expect(SavedWordList.countText(2) == "2 saved words")
    }

    @Test("a search matching none of the saved words: no match; no saved words: no words")
    func contentSearch() {
        #expect(SavedWordList.content(displayed: 2, saved: 3, source: .search, settled: true) == .words)
        #expect(SavedWordList.content(displayed: 0, saved: 3, source: .search, settled: true) == .noMatch)
        #expect(SavedWordList.content(displayed: 0, saved: 0, source: .search, settled: true) == .noWords)
    }

    @Test("never no match before the displayed list has arrived, for every word, or for a language")
    func contentNoFlash() {
        #expect(SavedWordList.content(displayed: 0, saved: 3, source: .search, settled: false) == .pending)
        #expect(SavedWordList.content(displayed: 0, saved: 3, source: .all, settled: false) == .pending)
        // Every word's list empty while the other list still holds the deleted word.
        #expect(SavedWordList.content(displayed: 0, saved: 1, source: .all, settled: true) == .noWords)
        #expect(SavedWordList.content(displayed: 0, saved: 3, source: .language, settled: true) == .pending)
        #expect(SavedWordList.content(displayed: 1, saved: 3, source: .all, settled: false) == .words)
    }

    @Test("the count line reads every saved word while a search or a language shows none, and before the list arrives")
    func countLine() {
        #expect(SavedWordList.countLine(displayed: 2, saved: 3, source: .search, settled: true) == "2 saved words")
        #expect(SavedWordList.countLine(displayed: 0, saved: 3, source: .search, settled: true) == "3 saved words")
        #expect(SavedWordList.countLine(displayed: 0, saved: 1, source: .search, settled: true) == "1 saved word")
        #expect(SavedWordList.countLine(displayed: 0, saved: 0, source: .search, settled: true) == "0 saved words")
        #expect(SavedWordList.countLine(displayed: 0, saved: 3, source: .all, settled: false) == "3 saved words")
        #expect(SavedWordList.countLine(displayed: 0, saved: 3, source: .language, settled: true) == "3 saved words")
        // Every word's list empty: 0, not the deleted word the other list still holds.
        #expect(SavedWordList.countLine(displayed: 0, saved: 1, source: .all, settled: true) == "0 saved words")
    }

    @Test("language pills are the distinct source languages, sorted")
    func languages() {
        let words = ["en", "de", "en", "uk"].map { Self.word("w", lang: $0) }
        #expect(SavedWordList.languages(words) == ["de", "en", "uk"])
        #expect(SavedWordList.languages([]) == [])
    }

    @Test("language codes sort by UTF-16 code units, distinct by exact text")
    func languagesUTF16Order() {
        // U+FF41 (fullwidth a) sorts after U+10000 by scalar, before it by UTF-16 unit (0xD800).
        // "é" precomposed and decomposed are two codes for Kotlin.
        let codes = ["\u{FF41}", "\u{10000}", "e\u{301}", "\u{E9}", "\u{E9}"]
        let words = codes.map { Self.word("w", lang: $0) }
        let result = SavedWordList.languages(words)
        #expect(result.map { Array($0.unicodeScalars) } == ["e\u{301}", "\u{E9}", "\u{10000}", "\u{FF41}"].map { Array($0.unicodeScalars) })
    }

    @Test("badges use Language.badge, an unknown code upper-cased (Differs 11)")
    func badge() {
        #expect(SavedWordList.badge("en") == "EN")
        #expect(SavedWordList.badge("uk") == "UA")
        #expect(SavedWordList.badge("la") == "LA")
    }
}

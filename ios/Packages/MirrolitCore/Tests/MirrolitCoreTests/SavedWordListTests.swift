import Foundation
import Testing
@testable import MirrolitCore

/// The Words list's rules besides the rows (WordsMasterPane.kt, WordsDetailPane.kt:536-547, Plural.kt).
@Suite struct SavedWordListTests {

    private static let hour: Int64 = 3_600_000
    private static let day: Int64 = 86_400_000
    /// 2026-12-18 12:00 UTC.
    private static let now: Int64 = 1_797_595_200_000
    private static let utc = TimeZone(identifier: "UTC")!

    private static func label(ago: Int64, timeZone: TimeZone = utc) -> String {
        SavedWordList.relativeDate(now - ago, now: now, timeZone: timeZone)
    }

    private static func word(_ text: String, lang: String = "en", savedAt: Int64 = 0) -> SavedWord {
        SavedWord(
            word: text, sourceLang: lang, targetLang: "de", translation: "t", bookUri: nil, bookTitle: "B",
            chapterIndex: 0, paragraphIndex: 0, contextSnippet: "", savedAt: savedAt
        )
    }

    @Test("today and yesterday are whole 24 h periods, 1 ms either side")
    func todayAndYesterday() {
        #expect(Self.label(ago: 1) == "Today")
        #expect(Self.label(ago: Self.day - 1) == "Today")
        #expect(Self.label(ago: Self.day) == "Yesterday")
        #expect(Self.label(ago: 2 * Self.day - 1) == "Yesterday")
    }

    @Test("two to six days read N days ago")
    func daysAgo() {
        #expect(Self.label(ago: 2 * Self.day) == "2 days ago")
        #expect(Self.label(ago: 6 * Self.day) == "6 days ago")
        #expect(Self.label(ago: 7 * Self.day - 1) == "6 days ago")
    }

    @Test("seven to 29 days read in weeks, 1 week ago singular (Differs 4)")
    func weeksAgo() {
        #expect(Self.label(ago: 7 * Self.day) == "1 week ago")
        #expect(Self.label(ago: 13 * Self.day) == "1 week ago")
        #expect(Self.label(ago: 14 * Self.day) == "2 weeks ago")
        #expect(Self.label(ago: 29 * Self.day) == "4 weeks ago")
        #expect(Self.label(ago: 30 * Self.day - 1) == "4 weeks ago")
    }

    @Test("30 days and more read as the save's month, in another year too")
    func monthLabel() {
        #expect(Self.label(ago: 30 * Self.day) == "Nov 2026")
        #expect(Self.label(ago: 400 * Self.day) == "Nov 2025")
    }

    @Test("a save time in the future reads Today (Differs 4)")
    func futureSave() {
        #expect(Self.label(ago: -3 * Self.day) == "Today")
        #expect(Self.label(ago: -1) == "Today")
    }

    @Test("an absurd save time never traps: far past is a month label, far future Today")
    func extremeSaveTimes() {
        // now - Int64.min overflows; the label is the month of that instant, whatever ICU prints.
        let farPast = SavedWordList.relativeDate(Int64.min, now: Self.now, timeZone: Self.utc)
        #expect(!["Today", "Yesterday"].contains(farPast) && !farPast.hasSuffix(" ago"))
        #expect(SavedWordList.relativeDate(Int64.max, now: Self.now, timeZone: Self.utc) == "Today")
        #expect(SavedWordList.relativeDate(Int64.max, now: Int64.min, timeZone: Self.utc) == "Today")
    }

    @Test("the month label is in the given time zone, east and west of UTC at a month's edge")
    func timeZoneAtMonthEdge() {
        // 2026-11-01 02:00 UTC: still October in Los Angeles.
        let savedAt: Int64 = 1_793_498_400_000
        let now = savedAt + 45 * Self.day
        #expect(SavedWordList.relativeDate(savedAt, now: now, timeZone: Self.utc) == "Nov 2026")
        #expect(
            SavedWordList.relativeDate(savedAt, now: now, timeZone: TimeZone(identifier: "America/Los_Angeles")!)
                == "Oct 2026"
        )
        // 2026-10-31 22:00 UTC: already November in Tokyo.
        let lateOctober = savedAt - 4 * Self.hour
        #expect(SavedWordList.relativeDate(lateOctober, now: now, timeZone: Self.utc) == "Oct 2026")
        #expect(
            SavedWordList.relativeDate(lateOctober, now: now, timeZone: TimeZone(identifier: "Asia/Tokyo")!)
                == "Nov 2026"
        )
    }

    @Test("groups are consecutive runs by label, words in input order")
    func groupsInOrder() {
        let words = [
            Self.word("a", savedAt: Self.now - Self.hour),
            Self.word("b", savedAt: Self.now - 2 * Self.hour),
            Self.word("c", savedAt: Self.now - 30 * Self.hour),
            Self.word("d", savedAt: Self.now - 3 * Self.day),
            Self.word("e", savedAt: Self.now - 3 * Self.day - Self.hour),
        ]
        let groups = SavedWordList.groups(words, now: Self.now, timeZone: Self.utc)
        #expect(groups.map(\.label) == ["Today", "Yesterday", "3 days ago"])
        #expect(groups.map { $0.words.map(\.word) } == [["a", "b"], ["c"], ["d", "e"]])
    }

    @Test("a label that comes back joins its first group (Kotlin groupBy)")
    func groupsLabelComesBack() {
        let words = [
            Self.word("a", savedAt: Self.now - Self.hour),
            Self.word("b", savedAt: Self.now - 30 * Self.hour),
            Self.word("c", savedAt: Self.now - 2 * Self.hour),
        ]
        let groups = SavedWordList.groups(words, now: Self.now, timeZone: Self.utc)
        #expect(groups.map(\.label) == ["Today", "Yesterday"])
        #expect(groups.map { $0.words.map(\.word) } == [["a", "c"], ["b"]])
    }

    @Test("an empty list has no groups")
    func groupsEmpty() {
        #expect(SavedWordList.groups([], now: Self.now, timeZone: Self.utc).isEmpty)
    }

    @Test("the count line is plural unless 1")
    func countText() {
        #expect(SavedWordList.countText(0) == "0 saved words")
        #expect(SavedWordList.countText(1) == "1 saved word")
        #expect(SavedWordList.countText(2) == "2 saved words")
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

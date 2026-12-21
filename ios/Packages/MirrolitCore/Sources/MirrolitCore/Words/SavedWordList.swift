import Foundation

/// What the Words list shows besides the rows (WordsMasterPane.kt, WordsDetailPane.kt:536-547).
public enum SavedWordList {
    public struct Group: Equatable, Sendable {
        public let label: String
        public let words: [SavedWord]

        public init(label: String, words: [SavedWord]) {
            self.label = label
            self.words = words
        }
    }

    private static let millisPerDay: Int64 = 86_400_000

    /// days = the number of calendar days from `savedAt` to `now` in `calendar` (midnight to midnight
    /// in its time zone). days <= 0 → "Today"; 1 → "Yesterday"; < 7 → "N days ago"; < 30 →
    /// "1 week ago" / "N weeks ago" (N = days / 7); else "MMM yyyy" of savedAt, en_US_POSIX, in the
    /// calendar's time zone.
    ///
    /// Differs from Android: the days are calendar days, not whole 24-hour periods since `savedAt`
    /// (the user's answer of 2026-12-19: a word saved at 23:00 reads "Yesterday" at 08:00 the next
    /// morning, and a daylight-saving day counts as one day). Differs 4: "1 week ago" (Android:
    /// "1 weeks ago"), and a save time in the future reads "Today" (Android: "-3 days ago"). The
    /// month label is English.
    public static func relativeDate(_ savedAt: Int64, now: Int64, calendar: Calendar) -> String {
        guard savedAt < now else { return "Today" }
        // Overflow-safe: an absurd savedAt must not trap. Over 40 days of milliseconds is 30 calendar
        // days or more in any time zone (a day is 23 to 25 hours): no calendar arithmetic out there.
        let (diffMs, overflow) = now.subtractingReportingOverflow(savedAt)
        if overflow || diffMs > 40 * millisPerDay { return monthLabel(savedAt, timeZone: calendar.timeZone) }
        let days = calendarDays(from: savedAt, to: now, calendar)
        switch days {
        case ...0: return "Today"
        case 1: return "Yesterday"
        case ..<7: return "\(days) days ago"
        case ..<30:
            let weeks = days / 7
            return weeks == 1 ? "1 week ago" : "\(weeks) weeks ago"
        default: return monthLabel(savedAt, timeZone: calendar.timeZone)
        }
    }

    /// The days between the two instants' dates in `calendar`'s time zone, without the time of day:
    /// each date (year, month, day, Gregorian) is put at noon UTC and the whole days between counted.
    /// Never `startOfDay`: on a day whose midnight does not exist (daylight saving starting at 00:00,
    /// Cairo, Santiago, Beirut, Havana) it is 01:00 and a difference from it came out a day short.
    private static func calendarDays(from savedAt: Int64, to now: Int64, _ calendar: Calendar) -> Int {
        var local = Calendar(identifier: .gregorian)
        local.timeZone = calendar.timeZone
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        func noon(_ millis: Int64) -> Date? {
            var date = local.dateComponents(
                [.era, .year, .month, .day], from: Date(timeIntervalSince1970: TimeInterval(millis) / 1000))
            date.hour = 12
            return utc.date(from: date)
        }
        guard let start = noon(savedAt), let end = noon(now) else { return 0 }
        return utc.dateComponents([.day], from: start, to: end).day ?? 0
    }

    private static func monthLabel(_ savedAt: Int64, timeZone: TimeZone) -> String {
        let style = Date.VerbatimFormatStyle(
            format: "\(month: .abbreviated) \(year: .padded(4))",
            locale: Locale(identifier: "en_US_POSIX"),
            timeZone: timeZone,
            calendar: Calendar(identifier: .gregorian)
        )
        return Date(timeIntervalSince1970: TimeInterval(savedAt) / 1000).formatted(style)
    }

    /// Kotlin `groupBy` of `relativeDate`, in the input's order (the list is savedAt DESC): groups by
    /// first appearance, each holding every word with its label in input order (a label that comes
    /// back later joins its first group). The view upper-cases the label.
    public static func groups(_ words: [SavedWord], now: Int64, calendar: Calendar) -> [Group] {
        var labels: [String] = []
        var members: [String: [SavedWord]] = [:]
        for word in words {
            let label = relativeDate(word.savedAt, now: now, calendar: calendar)
            if members[label] == nil {
                labels.append(label)
                members[label] = [word]
            } else {
                members[label]?.append(word)
            }
        }
        return labels.map { Group(label: $0, words: members[$0] ?? []) }
    }

    /// What the displayed list follows.
    public enum Source: Equatable, Sendable {
        /// Every word.
        case all
        /// One language's words (the pills).
        case language
        /// A search.
        case search
    }

    /// What the list shows in place of its rows.
    public enum Content: Equatable, Sendable {
        /// The displayed list has words: the rows, by date.
        case words
        /// Words are saved, but the search matches none: "No words match", no hint.
        case noMatch
        /// No word is saved: "No saved words yet" and the long-press hint.
        case noWords
        /// Nothing yet: the displayed list for the current source has not arrived, or it disagrees
        /// with every word for a moment (the two lists arrive independently).
        case pending
    }

    /// Differs from Android (the user's answer of 2026-12-19): a search that matches none of the saved
    /// words is "no match", not "no saved words yet". Decided only from a consistent pair, so that no
    /// message flashes while the two lists arrive one after the other:
    /// - `settled`: the displayed observation for the current source has delivered a list; before
    ///   that an empty list is `.pending`;
    /// - every word (`.all`): an empty list really is no words (`saved` may still hold a deleted word);
    /// - a language: its pill comes from every word, so an empty list is a moment between the two lists
    ///   (the filter then goes back to All): `.pending`;
    /// - a search: `.noMatch` while words are saved.
    public static func content(displayed: Int, saved: Int, source: Source, settled: Bool) -> Content {
        if displayed > 0 { return .words }
        if !settled { return .pending }
        switch source {
        case .all: return .noWords
        case .language: return .pending
        case .search: return saved > 0 ? .noMatch : .noWords
        }
    }

    /// The count line: the displayed words' count; while the displayed list is empty for a search, a
    /// language, or before it arrives, every saved word's ("3 saved words" for a search that matches
    /// nothing, not "0 saved words"). Every word's list empty reads "0 saved words".
    public static func countLine(displayed: Int, saved: Int, source: Source, settled: Bool) -> String {
        if displayed > 0 { return countText(displayed) }
        return countText(source == .all && settled ? 0 : saved)
    }

    /// "1 saved word", "N saved words" (Plural.kt: "s" unless 1; "0 saved words").
    public static func countText(_ count: Int) -> String {
        "\(count) saved \(count == 1 ? "word" : "words")"
    }

    /// Distinct sourceLang codes, sorted (Kotlin `distinct().sorted()` on strings: exact text, ordered
    /// by UTF-16 code units).
    public static func languages(_ words: [SavedWord]) -> [String] {
        let sorted = words.map(\.sourceLang).sorted { $0.utf16.lexicographicallyPrecedes($1.utf16) }
        var result: [String] = []
        for code in sorted where result.last.map({ !$0.utf16.elementsEqual(code.utf16) }) ?? true {
            result.append(code)
        }
        return result
    }

    /// `Language.fromCodeOrNull(code)?.badge ?? code.uppercased()` (Differs 11).
    public static func badge(_ code: String) -> String {
        Language.fromCodeOrNull(code)?.badge ?? code.uppercased()
    }
}

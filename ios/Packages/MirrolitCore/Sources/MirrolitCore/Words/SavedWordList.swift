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

    /// The days between the two instants' dates in `calendar`, each taken from its start of day.
    private static func calendarDays(from savedAt: Int64, to now: Int64, _ calendar: Calendar) -> Int {
        let start = calendar.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(savedAt) / 1000))
        let end = calendar.startOfDay(for: Date(timeIntervalSince1970: TimeInterval(now) / 1000))
        return calendar.dateComponents([.day], from: start, to: end).day ?? 0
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

    /// What the list shows in place of its rows.
    public enum Content: Equatable, Sendable {
        /// The displayed list has words: the rows, by date.
        case words
        /// Words are saved, but a search or a language filter hides them all: "No words match", no hint.
        case noMatch
        /// No word is saved: "No saved words yet" and the long-press hint.
        case noWords
    }

    /// Differs from Android (the user's answer of 2026-12-19): an empty displayed list while words
    /// are saved is "no match", not "no saved words yet".
    public static func content(displayed: Int, saved: Int) -> Content {
        if displayed > 0 { return .words }
        return saved > 0 ? .noMatch : .noWords
    }

    /// The count line: the displayed words' count, or every saved word's while the displayed list is
    /// empty (a search that matches nothing reads "3 saved words", not "0 saved words").
    public static func countLine(displayed: Int, saved: Int) -> String {
        countText(displayed > 0 ? displayed : saved)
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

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

    /// diff = (now - savedAt) / 86_400_000, truncated. diff <= 0 → "Today"; 1 → "Yesterday";
    /// < 7 → "N days ago"; < 30 → "1 week ago" / "N weeks ago" (N = diff / 7); else "MMM yyyy" of
    /// savedAt, en_US_POSIX, in `timeZone`.
    ///
    /// Differs 4: "1 week ago" (Android: "1 weeks ago"), and a save time in the future reads "Today"
    /// (Android: "-3 days ago"). The month label is English in the given time zone.
    public static func relativeDate(_ savedAt: Int64, now: Int64, timeZone: TimeZone) -> String {
        // Overflow-safe: an absurd savedAt must not trap.
        let (diffMs, overflow) = now.subtractingReportingOverflow(savedAt)
        let diffDays = overflow ? (savedAt > now ? Int64.min : Int64.max) / millisPerDay : diffMs / millisPerDay
        switch diffDays {
        case ...0: return "Today"
        case 1: return "Yesterday"
        case ..<7: return "\(diffDays) days ago"
        case ..<30:
            let weeks = diffDays / 7
            return weeks == 1 ? "1 week ago" : "\(weeks) weeks ago"
        default: return monthLabel(savedAt, timeZone: timeZone)
        }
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
    public static func groups(_ words: [SavedWord], now: Int64, timeZone: TimeZone) -> [Group] {
        var labels: [String] = []
        var members: [String: [SavedWord]] = [:]
        for word in words {
            let label = relativeDate(word.savedAt, now: now, timeZone: timeZone)
            if members[label] == nil {
                labels.append(label)
                members[label] = [word]
            } else {
                members[label]?.append(word)
            }
        }
        return labels.map { Group(label: $0, words: members[$0] ?? []) }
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

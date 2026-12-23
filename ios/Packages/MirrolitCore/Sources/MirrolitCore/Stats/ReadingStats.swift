import Foundation

/// ReadingStats.kt: minutes read on one day.
public struct DailyMinutes: Equatable, Sendable {
    public let day: ReadingDay
    public let minutes: Int
    public init(day: ReadingDay, minutes: Int) {
        self.day = day
        self.minutes = minutes
    }
}

/// ReadingStats.kt: minutes read in one book (by its title).
public struct BookMinutes: Equatable, Sendable {
    public let title: String
    public let minutes: Int
    public init(title: String, minutes: Int) {
        self.title = title
        self.minutes = minutes
    }
}

/// ReadingStats.kt: minutes read in one language (by its code).
public struct LangMinutes: Equatable, Sendable {
    public let lang: String
    public let minutes: Int
    public init(lang: String, minutes: Int) {
        self.lang = lang
        self.minutes = minutes
    }
}

/// GetStreakUseCase.kt `StreakResult`.
public struct StreakResult: Equatable, Sendable {
    public let current: Int
    public let longest: Int
    public init(current: Int, longest: Int) {
        self.current = current
        self.longest = longest
    }
    public static let none = StreakResult(current: 0, longest: 0)
}

/// ReadingSessionDao.kt's aggregates, GetStreakUseCase.kt and the rolling windows, computed from the
/// sessions themselves (Phase 4D Differs 1). Pure: the clock value and the calendar are passed in.
public enum ReadingStats {
    public static let millisPerDay: Int64 = 86_400_000

    /// ReadingSessionRepositoryImpl.kt / AlmanacViewModel.kt / HomeViewModel.kt: now − daysBack × 24 h.
    /// The one place a window is computed (open question 1).
    public static func since(daysBack: Int, now: Int64) -> Int64 {
        let (span, spanOverflow) = Int64(daysBack).multipliedReportingOverflow(by: millisPerDay)
        if spanOverflow { return daysBack > 0 ? .min : .max }
        let (since, overflow) = now.subtractingReportingOverflow(span)
        if overflow { return span > 0 ? .min : .max }
        return since
    }

    /// observeDailyMinutes: the sessions with startedAt >= since, grouped by `ReadingDay(startedAt, calendar)`;
    /// minutes = (sum of durationSeconds) / 60 per day; ordered by day.
    public static func dailyMinutes(_ sessions: [ReadingSession], since: Int64, calendar: Calendar) -> [DailyMinutes] {
        var seconds: [ReadingDay: Int] = [:]
        let gregorian = ReadingDay.gregorian(in: calendar.timeZone)
        for session in sessions where session.startedAt >= since {
            seconds[ReadingDay(epochMillis: session.startedAt, gregorian: gregorian), default: 0] &+=
                session.durationSeconds
        }
        return seconds.map { DailyMinutes(day: $0.key, minutes: $0.value / 60) }.sorted { $0.day < $1.day }
    }

    /// observeTimeByBook: grouped by exact bookTitle; (sum of seconds) / 60; minutes descending, then title by
    /// scalars ascending (Differs 2); the first 8.
    public static let topBooks = 8

    public static func timeByBook(_ sessions: [ReadingSession], since: Int64) -> [BookMinutes] {
        let groups = exactSums(sessions, since: since, key: \.bookTitle)
        return groups
            .sorted { a, b in
                a.seconds / 60 != b.seconds / 60 ? a.seconds / 60 > b.seconds / 60 : scalarsBefore(a.key, b.key)
            }
            .prefix(topBooks)
            .map { BookMinutes(title: $0.key.string, minutes: $0.seconds / 60) }
    }

    /// observeTimeByLang: grouped by exact sourceLang; (sum of seconds) / 60; code by scalars ascending.
    public static func timeByLang(_ sessions: [ReadingSession], since: Int64) -> [LangMinutes] {
        exactSums(sessions, since: since, key: \.sourceLang)
            .sorted { scalarsBefore($0.key, $1.key) }
            .map { LangMinutes(lang: $0.key.string, minutes: $0.seconds / 60) }
    }

    /// GetStreakUseCase.kt over `daily` (the caller passes the last 365 days): active = minutes > 0.
    /// current: from `today` back while active (0 when today is not); longest: the longest run of
    /// consecutive active days in `daily`.
    public static let streakDays = 365

    public static func streak(_ daily: [DailyMinutes], today: ReadingDay) -> StreakResult {
        let active = Set(daily.filter { $0.minutes > 0 }.map(\.day))
        var current = 0
        var day = today
        while active.contains(day) {
            current += 1
            day = day.adding(days: -1)
        }
        var longest = 0
        var run = 0
        var previous: ReadingDay?
        for d in active.sorted() {
            run = (previous.map { d == $0.adding(days: 1) } ?? true) ? run + 1 : 1
            longest = max(longest, run)
            previous = d
        }
        return StreakResult(current: current, longest: longest)
    }

    /// AlmanacViewModel.rangeWords / HomeViewModel savedWordsThisWeek: words with savedAt >= since.
    public static func savedWords(_ words: [SavedWord], since: Int64) -> Int {
        words.lazy.filter { $0.savedAt >= since }.count
    }

    // MARK: - Exact grouping

    private struct Group {
        let key: ExactKey
        var seconds: Int
    }

    /// Seconds summed per exact key (SQLite's byte-exact `GROUP BY`), in no particular order.
    private static func exactSums(
        _ sessions: [ReadingSession], since: Int64, key: KeyPath<ReadingSession, String>
    ) -> [Group] {
        var sums: [ExactKey: Int] = [:]
        for session in sessions where session.startedAt >= since {
            sums[ExactKey(session[keyPath: key]), default: 0] &+= session.durationSeconds
        }
        return sums.map { Group(key: $0.key, seconds: $0.value) }
    }

    /// Ascending by Unicode scalar values (UTF-8 byte order, as SQLite's BINARY collation).
    private static func scalarsBefore(_ a: ExactKey, _ b: ExactKey) -> Bool {
        a.scalars.lexicographicallyPrecedes(b.scalars) { $0.value < $1.value }
    }
}

/// AlmanacScreen.kt `languageBadge` with Differs 9: the part before "-" (kotlinSubstringBefore), kotlinTrim;
/// empty or "und" (ignoring case) → "UNKNOWN"; else `SavedWordList.badge(base)` ("UA" for Ukrainian).
public func languageBadge(_ code: String) -> String {
    let base = code.kotlinSubstringBefore("-").kotlinTrim()
    if base.isEmpty || base.kotlinEqualsIgnoringCase("und") { return "UNKNOWN" }
    return SavedWordList.badge(base)
}

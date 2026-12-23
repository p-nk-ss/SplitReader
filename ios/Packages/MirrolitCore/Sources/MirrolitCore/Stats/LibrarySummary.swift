import Foundation

/// The Library's summary (HomeViewModel.kt `statsFlow` + HomeSections.kt).
public struct LibrarySummary: Equatable, Sendable {
    /// GetStreakUseCase().current.
    public let streakDays: Int
    /// Sum of dailyMinutes of today and the six days before (calendar days, `ReadingStats.since`).
    public let weeklyMinutes: Int
    /// Words saved today or in the six days before.
    public let savedWordsThisWeek: Int
    /// Minutes of the sessions started since local midnight (floored).
    public let minutesToday: Int
    /// ReadingGoal.weeklyMinutes.
    public let weeklyGoal: Int

    public init(
        streakDays: Int, weeklyMinutes: Int, savedWordsThisWeek: Int, minutesToday: Int,
        weeklyGoal: Int = ReadingGoal.weeklyMinutes
    ) {
        self.streakDays = streakDays
        self.weeklyMinutes = weeklyMinutes
        self.savedWordsThisWeek = savedWordsThisWeek
        self.minutesToday = minutesToday
        self.weeklyGoal = weeklyGoal
    }

    public static let empty = LibrarySummary(streakDays: 0, weeklyMinutes: 0, savedWordsThisWeek: 0, minutesToday: 0)

    public static func make(sessions: [ReadingSession], words: [SavedWord], now: Int64, calendar: Calendar)
        -> LibrarySummary
    {
        func window(_ daysBack: Int) -> StatsWindow { ReadingStats.since(daysBack: daysBack, now: now, calendar: calendar) }
        func minutes(daysBack: Int) -> Int {
            ReadingStats.dailyMinutes(sessions, since: window(daysBack)).reduce(0) { $0 &+ $1.minutes }
        }
        let streakDaily = ReadingStats.dailyMinutes(sessions, since: window(ReadingStats.streakDays))
        return LibrarySummary(
            streakDays: ReadingStats.streak(streakDaily, today: ReadingDay(epochMillis: now, calendar: calendar)).current,
            weeklyMinutes: minutes(daysBack: 7),
            savedWordsThisWeek: ReadingStats.savedWords(words, since: window(7)),
            minutesToday: minutes(daysBack: 1)
        )
    }

    /// GreetingBlock: "\(w) \(plural(w, "minute")) of reading this week · \(s) \(plural(s, "word")) saved.";
    /// nil when both are 0.
    public var statsLine: String? {
        guard weeklyMinutes > 0 || savedWordsThisWeek > 0 else { return nil }
        return "\(weeklyMinutes) \(plural(weeklyMinutes, "minute")) of reading this week · "
            + "\(savedWordsThisWeek) \(plural(savedWordsThisWeek, "word")) saved."
    }

    /// StreakLabel: "\(n)-day streak" when n > 0, else "Start your streak".
    public var streakLabel: String { streakDays > 0 ? "\(streakDays)-day streak" : "Start your streak" }

    /// " · keep it warm" when n > 0, else nil.
    public var streakSuffix: String? { streakDays > 0 ? " · keep it warm" : nil }

    /// MinutesRatio: "\(weeklyMinutes)/\(weeklyGoal)m".
    public var ratio: String { "\(weeklyMinutes)/\(weeklyGoal)m" }

    /// HeroLastOpenedCard: "+\(minutesToday) MIN TODAY"; nil at 0.
    public var todayLine: String? { minutesToday > 0 ? "+\(minutesToday) MIN TODAY" : nil }

    public struct StreakBarDay: Equatable, Sendable {
        public let daysAgo: Int
        public let lit: Bool
        public let isToday: Bool

        public init(daysAgo: Int, lit: Bool, isToday: Bool) {
            self.daysAgo = daysAgo
            self.lit = lit
            self.isToday = isToday
        }
    }

    /// StreakBar: 6 … 0 days ago; lit = daysAgo < streakDays || daysAgo == 0.
    public var streakBar: [StreakBarDay] {
        (0...6).reversed().map { daysAgo in
            StreakBarDay(daysAgo: daysAgo, lit: daysAgo < streakDays || daysAgo == 0, isToday: daysAgo == 0)
        }
    }
}

import Foundation

/// AlmanacViewModel.kt `TimeRange`.
public enum TimeRange: String, CaseIterable, Sendable {
    case week, month, year, all

    /// "Week", "Month", "Year", "All time".
    public var label: String {
        switch self {
        case .week: "Week"
        case .month: "Month"
        case .year: "Year"
        case .all: "All time"
        }
    }

    /// Calendar days, today included (`ReadingStats.since`): 7, 30, 365, 3650.
    public var daysBack: Int {
        switch self {
        case .week: 7
        case .month: 30
        case .year: 365
        case .all: 3650
        }
    }

    /// "all time" for .all, else "this " + label lowercased ("this week", "this month", "this year").
    public var periodLabel: String {
        self == .all ? "all time" : "this " + label.lowercased()
    }

    /// "of 180 this week" for .week, else periodLabel (AlmanacScreen.kt: the goal is a weekly target).
    public var minutesCaption: String {
        self == .week ? "of \(ReadingGoal.weeklyMinutes) this week" : periodLabel
    }
}

/// HomeUiState.kt `weeklyGoal`: minutes; also the Almanac's "of 180 this week".
public enum ReadingGoal {
    public static let weeklyMinutes = 180
}

/// Everything the Almanac shows for one range at one instant (AlmanacViewModel.kt + AlmanacScreen.kt).
public struct AlmanacFigures: Equatable, Sendable {
    public let range: TimeRange
    /// Over the last 365 days (ReadingStats.streakDays), whatever the range.
    public let streak: StreakResult
    /// The range's days.
    public let daily: [DailyMinutes]
    /// Sum of daily minutes (each day floored).
    public let rangeMinutes: Int
    /// Sum of minutes × 2 ("rough approx: 2 pages/min").
    public let rangePages: Int
    /// Words saved since the range's start.
    public let rangeWords: Int
    public let timeByBook: [BookMinutes]
    public let timeByLang: [LangMinutes]
    /// From every session (Differs 6).
    public let week: WeekChart
    /// From every session (Differs 7).
    public let heatmap: Heatmap

    public init(
        range: TimeRange, streak: StreakResult, daily: [DailyMinutes], rangeMinutes: Int, rangePages: Int,
        rangeWords: Int, timeByBook: [BookMinutes], timeByLang: [LangMinutes], week: WeekChart, heatmap: Heatmap
    ) {
        self.range = range
        self.streak = streak
        self.daily = daily
        self.rangeMinutes = rangeMinutes
        self.rangePages = rangePages
        self.rangeWords = rangeWords
        self.timeByBook = timeByBook
        self.timeByLang = timeByLang
        self.week = week
        self.heatmap = heatmap
    }

    /// streak.current > 0 || rangeMinutes > 0 (AlmanacScreen.kt).
    public var hasData: Bool { streak.current > 0 || rangeMinutes > 0 }

    public var minutesUnit: String { "\(rangeMinutes) \(plural(rangeMinutes, "minute"))" }
    public var pagesUnit: String { "\(rangePages) \(plural(rangePages, "page"))" }
    public var wordsUnit: String { "\(rangeWords) \(plural(rangeWords, "word"))" }

    /// "saved " + periodLabel.
    public var wordsCaption: String { "saved " + range.periodLabel }

    /// "\(longest) \(plural(longest, "day"))".
    public var longestText: String { "\(streak.longest) \(plural(streak.longest, "day"))" }

    public static func make(
        sessions: [ReadingSession], words: [SavedWord], range: TimeRange, now: Int64, calendar: Calendar
    ) -> AlmanacFigures {
        let today = ReadingDay(epochMillis: now, calendar: calendar)
        let since = ReadingStats.since(daysBack: range.daysBack, now: now, calendar: calendar)
        let daily = ReadingStats.dailyMinutes(sessions, since: since)
        let streakDaily = ReadingStats.dailyMinutes(
            sessions, since: ReadingStats.since(daysBack: ReadingStats.streakDays, now: now, calendar: calendar))
        let everyDay = ReadingStats.dailyMinutes(sessions, since: .everyDay(calendar))
        let minutes = daily.reduce(0) { $0 &+ $1.minutes }
        return AlmanacFigures(
            range: range,
            streak: ReadingStats.streak(streakDaily, today: today),
            daily: daily,
            rangeMinutes: minutes,
            rangePages: daily.reduce(0) { $0 &+ $1.minutes &* 2 },
            rangeWords: ReadingStats.savedWords(words, since: since),
            timeByBook: ReadingStats.timeByBook(sessions, since: since),
            timeByLang: ReadingStats.timeByLang(sessions, since: since),
            week: WeekChart.make(daily: everyDay, today: today),
            heatmap: Heatmap.make(daily: everyDay, today: today)
        )
    }

    /// No sessions, no words. The two cards have no days (no instant is known): the screen shows the
    /// empty state, which draws neither.
    public static func empty(_ range: TimeRange) -> AlmanacFigures {
        AlmanacFigures(
            range: range, streak: .none, daily: [], rangeMinutes: 0, rangePages: 0, rangeWords: 0, timeByBook: [],
            timeByLang: [], week: WeekChart(bars: []), heatmap: Heatmap(columns: [], activeDays: 0, totalMinutes: 0))
    }
}

/// The "THIS WEEK" card (AlmanacScreen.kt `WeeklyBarChartCard` with Differs 6).
public struct WeekChart: Equatable, Sendable {
    public struct Bar: Equatable, Sendable {
        /// accent / ink2 / bg3.
        public enum Tone: Equatable, Sendable { case today, read, none }
        public let day: ReadingDay
        /// The narrow English weekday: S M T W T F S (Java TextStyle.NARROW).
        public let label: String
        public let minutes: Int
        public let isToday: Bool
        /// Points: max(minutes / max × 100, 3); 3 when max is 0.
        public let height: Double
        /// today → .today (even at 0); minutes > 0 → .read; else .none.
        public let tone: Tone
        /// "\(minutes)m"; nil at 0.
        public var caption: String? { minutes > 0 ? "\(minutes)m" : nil }

        public init(day: ReadingDay, label: String, minutes: Int, isToday: Bool, height: Double, tone: Tone) {
            self.day = day
            self.label = label
            self.minutes = minutes
            self.isToday = isToday
            self.height = height
            self.tone = tone
        }
    }

    public static let maxBarHeight = 100.0, minBarHeight = 3.0

    /// today − 6 … today; empty in `AlmanacFigures.empty`.
    public let bars: [Bar]

    public init(bars: [Bar]) { self.bars = bars }

    private static let narrowWeekdays = ["S", "M", "T", "W", "T", "F", "S"]

    /// max = the largest of these seven days' minutes (Differs 6).
    public static func make(daily: [DailyMinutes], today: ReadingDay) -> WeekChart {
        let minutesByDay = Dictionary(daily.map { ($0.day, $0.minutes) }, uniquingKeysWith: &+)
        let days = (0...6).map { today.adding(days: $0 - 6) }
        let minutes = days.map { minutesByDay[$0] ?? 0 }
        let maxMinutes = minutes.max() ?? 0
        let bars = zip(days, minutes).map { day, mins in
            let isToday = day == today
            let height = maxMinutes > 0
                ? max(Double(mins) / Double(maxMinutes) * maxBarHeight, minBarHeight) : minBarHeight
            return Bar(
                day: day, label: narrowWeekdays[day.weekday - 1], minutes: mins, isToday: isToday, height: height,
                tone: isToday ? .today : (mins > 0 ? .read : .none))
        }
        return WeekChart(bars: bars)
    }
}

/// The "LAST 26 WEEKS" card (AlmanacScreen.kt `HeatmapCard` with Differs 7).
public struct Heatmap: Equatable, Sendable {
    public static let weeks = 26

    public struct Cell: Equatable, Sendable {
        public let day: ReadingDay
        public let minutes: Int
        public let level: Int

        public init(day: ReadingDay, minutes: Int, level: Int) {
            self.day = day
            self.minutes = minutes
            self.level = level
        }
    }

    /// columns[col][row], 26 × 7; day = today − 181 + col × 7 + row (the last cell is today);
    /// empty in `AlmanacFigures.empty`.
    public let columns: [[Cell]]
    /// Cells with minutes > 0.
    public let activeDays: Int
    /// The cells' minutes.
    public let totalMinutes: Int

    public init(columns: [[Cell]], activeDays: Int, totalMinutes: Int) {
        self.columns = columns
        self.activeDays = activeDays
        self.totalMinutes = totalMinutes
    }

    /// R.string.almanac_heatmap_summary: "%1$d ACTIVE DAYS · %2$d MIN"; "1 ACTIVE DAY" for exactly one day
    /// (the user's answer of 2026-12-23, open question 13; Android always "DAYS").
    public var summary: String {
        "\(activeDays) ACTIVE \(activeDays == 1 ? "DAY" : "DAYS") · \(totalMinutes) MIN"
    }

    /// 0 → 0; ≤ 10 → 1; ≤ 25 → 2; ≤ 60 → 3; else 4.
    public static func level(_ minutes: Int) -> Int {
        switch minutes {
        case ...0: 0
        case ...10: 1
        case ...25: 2
        case ...60: 3
        default: 4
        }
    }

    public static func make(daily: [DailyMinutes], today: ReadingDay) -> Heatmap {
        let minutesByDay = Dictionary(daily.map { ($0.day, $0.minutes) }, uniquingKeysWith: &+)
        let first = -(weeks * 7 - 1)
        let columns = (0..<weeks).map { col in
            (0..<7).map { row -> Cell in
                let day = today.adding(days: first + col * 7 + row)
                let minutes = minutesByDay[day] ?? 0
                return Cell(day: day, minutes: minutes, level: level(minutes))
            }
        }
        let cells = columns.joined()
        return Heatmap(
            columns: columns,
            activeDays: cells.lazy.filter { $0.minutes > 0 }.count,
            totalMinutes: cells.reduce(0) { $0 &+ $1.minutes })
    }
}

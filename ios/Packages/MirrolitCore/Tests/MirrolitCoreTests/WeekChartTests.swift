import Foundation
import Testing
@testable import MirrolitCore

/// AlmanacScreen.kt `WeeklyBarChartCard` with Differs 6 (scaled by its own seven days).
@Suite struct WeekChartTests {
    private typealias F = StatsFixtures

    /// A Monday.
    private static let today = F.d(2026, 12, 21)

    /// Minutes 0, 10, 0, 0, 20, 0, 0 for today − 6 … today.
    private static let daily = [
        DailyMinutes(day: F.d(2026, 12, 16), minutes: 10), DailyMinutes(day: F.d(2026, 12, 19), minutes: 20),
    ]

    @Test("seven bars, today − 6 … today, with narrow English weekdays")
    func bars() {
        let chart = WeekChart.make(daily: Self.daily, today: Self.today)
        #expect(chart.bars.map(\.day) == (0...6).map { Self.today.adding(days: $0 - 6) })
        #expect(chart.bars.map(\.label) == ["T", "W", "T", "F", "S", "S", "M"])
        #expect(chart.bars.map(\.isToday) == [false, false, false, false, false, false, true])
        #expect(chart.bars.map(\.minutes) == [0, 10, 0, 0, 20, 0, 0])
    }

    @Test("heights, tones and captions")
    func look() {
        let chart = WeekChart.make(daily: Self.daily, today: Self.today)
        #expect(chart.bars.map(\.height) == [3, 50, 3, 3, 100, 3, 3])
        #expect(chart.bars.map(\.tone) == [.none, .read, .none, .none, .read, .none, .today])
        #expect(chart.bars.map(\.caption) == [nil, "10m", nil, nil, "20m", nil, nil])
        #expect(WeekChart.maxBarHeight == 100 && WeekChart.minBarHeight == 3)
    }

    @Test("today with minutes is still today's tone")
    func todayWithMinutes() {
        let chart = WeekChart.make(daily: [DailyMinutes(day: Self.today, minutes: 5)], today: Self.today)
        #expect(chart.bars.last?.tone == .today)
        #expect(chart.bars.last?.caption == "5m")
        #expect(chart.bars.last?.height == 100)
    }

    @Test("an older day does not scale the bars (Differs 6)")
    func olderMaximum() {
        let older = Self.daily + [DailyMinutes(day: Self.today.adding(days: -8), minutes: 90)]
        #expect(
            WeekChart.make(daily: older, today: Self.today).bars.map(\.height)
                == WeekChart.make(daily: Self.daily, today: Self.today).bars.map(\.height))
    }

    @Test("nothing read: every bar is 3 pt")
    func allZero() {
        #expect(WeekChart.make(daily: [], today: Self.today).bars.map(\.height) == Array(repeating: 3, count: 7))
        let zeros = (0...6).map { DailyMinutes(day: Self.today.adding(days: -$0), minutes: 0) }
        #expect(WeekChart.make(daily: zeros, today: Self.today).bars.map(\.height) == Array(repeating: 3, count: 7))
    }
}

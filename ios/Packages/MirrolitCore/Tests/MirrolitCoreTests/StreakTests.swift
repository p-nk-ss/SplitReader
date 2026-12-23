import Foundation
import Testing
@testable import MirrolitCore

/// GetStreakUseCase.kt (Android has no test for it): the current and the longest run of active days.
@Suite struct StreakTests {
    private typealias F = StatsFixtures

    private static let today = F.d(2026, 12, 21)

    private static func days(_ entries: [(ReadingDay, Int)]) -> [DailyMinutes] {
        entries.map { DailyMinutes(day: $0.0, minutes: $0.1) }
    }

    @Test("today and the two days before")
    func threeDays() {
        let daily = Self.days([(F.d(2026, 12, 19), 5), (F.d(2026, 12, 20), 5), (Self.today, 5)])
        #expect(ReadingStats.streak(daily, today: Self.today) == StreakResult(current: 3, longest: 3))
    }

    @Test("nothing today: the current streak is 0")
    func nothingToday() {
        let daily = Self.days([(F.d(2026, 12, 19), 5), (F.d(2026, 12, 20), 5)])
        #expect(ReadingStats.streak(daily, today: Self.today) == StreakResult(current: 0, longest: 2))
    }

    @Test("a day with 0 minutes is not active")
    func zeroMinutes() {
        let daily = Self.days([(F.d(2026, 12, 20), 0), (Self.today, 1)])
        #expect(ReadingStats.streak(daily, today: Self.today) == StreakResult(current: 1, longest: 1))
    }

    @Test("the longest of two runs")
    func longestRun() {
        let daily = Self.days([
            (F.d(2026, 12, 1), 3), (F.d(2026, 12, 2), 3),
            (F.d(2026, 12, 5), 3), (F.d(2026, 12, 6), 3), (F.d(2026, 12, 7), 3), (F.d(2026, 12, 8), 3),
            (Self.today, 3),
        ])
        #expect(ReadingStats.streak(daily, today: Self.today) == StreakResult(current: 1, longest: 4))
    }

    @Test("across a year's end")
    func yearsEnd() {
        let today = F.d(2027, 1, 2)
        let daily = Self.days([(F.d(2026, 12, 30), 1), (F.d(2026, 12, 31), 1), (F.d(2027, 1, 1), 1), (today, 1)])
        #expect(ReadingStats.streak(daily, today: today) == StreakResult(current: 4, longest: 4))
    }

    @Test("across 29 February")
    func leapDay() {
        let today = F.d(2028, 3, 1)
        let daily = Self.days([(F.d(2028, 2, 28), 1), (F.d(2028, 2, 29), 1), (today, 1)])
        #expect(ReadingStats.streak(daily, today: today) == StreakResult(current: 3, longest: 3))
    }

    @Test("no days: no streak")
    func empty() {
        #expect(ReadingStats.streak([], today: Self.today) == .none)
        #expect(StreakResult.none == StreakResult(current: 0, longest: 0))
    }

    @Test("the input's order does not matter")
    func unsorted() {
        let daily = Self.days([
            (Self.today, 2), (F.d(2026, 12, 5), 3), (F.d(2026, 12, 20), 2), (F.d(2026, 12, 6), 3),
            (F.d(2026, 12, 7), 3),
        ])
        #expect(ReadingStats.streak(daily, today: Self.today) == StreakResult(current: 2, longest: 3))
        #expect(ReadingStats.streak(daily.reversed(), today: Self.today) == StreakResult(current: 2, longest: 3))
    }
}

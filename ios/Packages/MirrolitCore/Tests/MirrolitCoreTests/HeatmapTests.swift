import Foundation
import Testing
@testable import MirrolitCore

/// AlmanacScreen.kt `HeatmapCard` with Differs 7: the last 26 weeks ending today, whatever the range.
@Suite struct HeatmapTests {
    private typealias F = StatsFixtures

    private static let today = F.d(2026, 12, 21)

    @Test("26 columns of 7 days, from today − 181 to today")
    func grid() {
        let map = Heatmap.make(daily: [], today: Self.today)
        #expect(Heatmap.weeks == 26)
        #expect(map.columns.count == 26)
        #expect(map.columns.allSatisfy { $0.count == 7 })
        #expect(map.columns.first?.first?.day == Self.today.adding(days: -181))
        #expect(map.columns.last?.last?.day == Self.today)
        var rises = true
        for col in 0..<map.columns.count {
            for row in 0..<map.columns[col].count {
                rises = rises && map.columns[col][row].day == Self.today.adding(days: -181 + col * 7 + row)
            }
        }
        #expect(rises)
    }

    @Test("levels: 0, up to 10, 25, 60, more")
    func levels() {
        #expect([0, 1, 10, 11, 25, 26, 60, 61].map(Heatmap.level) == [0, 1, 1, 2, 2, 3, 3, 4])
    }

    @Test("the summary counts the grid's days")
    func summary() {
        let daily = [
            DailyMinutes(day: Self.today.adding(days: -182), minutes: 7),
            DailyMinutes(day: Self.today.adding(days: -181), minutes: 5),
            DailyMinutes(day: Self.today.adding(days: -3), minutes: 0),
            DailyMinutes(day: Self.today, minutes: 30),
        ]
        let map = Heatmap.make(daily: daily, today: Self.today)
        #expect(map.activeDays == 2)
        #expect(map.totalMinutes == 35)
        #expect(map.summary == "2 ACTIVE DAYS · 35 MIN")
        #expect(map.columns[0][0] == Heatmap.Cell(day: Self.today.adding(days: -181), minutes: 5, level: 1))
        #expect(map.columns[25][6] == Heatmap.Cell(day: Self.today, minutes: 30, level: 3))
        #expect(map.columns[25][3].minutes == 0 && map.columns[25][3].level == 0)
    }
}

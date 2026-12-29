import XCTest

/// Reading sessions, the Library's summary and the Almanac: the journey of `testAlmanac`.
@MainActor
final class AlmanacSmokeUITests: ReaderSmokeTestCase {
    /// Reading sessions and the Almanac (Plan 4D) on `en-novel.epub`, no pack. `-debugSessionHeadStart
    /// 300` makes every session 300 s plus the real time it lasted, so k sessions show N minutes with
    /// 5k ≤ N ≤ 5k + ⌊E / 60⌋, E the test's own time from the first open to the last leave: a lost
    /// session falls below 5k and a doubled one above the bound while E < 300 s. "Today" is since local
    /// midnight, so "+N MIN TODAY" is checked strictly only when the first (backdated) session began
    /// today; across midnight it may be absent or smaller (`sessionsStartedToday`). Nothing else depends
    /// on the date (no streak, no day count, no week bars). Existence, labels and values only: no
    /// frames, no sizes.
    func testAlmanac() {
        keepPortrait()
        var app = launch(["-debugFreshData", "-debugImport", books("en-novel.epub"), "-debugSessionHeadStart", "300"])
        waitForCards(app, [novel])

        // 1. The tabs, the empty Almanac in every range, the Library with nothing read (J-LIB-10, ALM-005).
        XCTAssertEqual(tabNames(app), ["Library", "Catalog", "Almanac", "Words", "Settings"], "the tabs in order")
        openAlmanacTab(app)
        let emptyTitle = element(app, "almanac_empty_title")
        let weekChart = element(app, "almanac_week_chart")
        XCTAssertTrue(emptyTitle.isThere(within: 10), "the empty Almanac")
        XCTAssertEqual(emptyTitle.label, "Open a book to start tracking your reading.")
        XCTAssertFalse(weekChart.exists, "no week chart while empty")
        for range in ["Month", "Year", "All time", "Week"] {
            rangeButton(app, range).tap()
            XCTAssertTrue(waitUntil(timeout: 3) { self.rangeButton(app, range).isSelected }, "precondition: \(range) selected")
            XCTAssertTrue(emptyTitle.exists, "still empty on \(range)")
            XCTAssertEqual(emptyTitle.label, "Open a book to start tracking your reading.", "on \(range)")
            XCTAssertFalse(weekChart.exists, "no week chart on \(range)")
        }
        app.buttons["Library"].firstMatch.tap()
        let streak = element(app, "library_streak")
        let statsLine = element(app, "library_stats_line")
        XCTAssertTrue(streak.isThere(within: 10), "the streak ribbon")
        XCTAssertFalse(statsLine.exists, "no summary line before any reading")
        XCTAssertEqual(streak.label, "Start your streak")
        XCTAssertEqual(streak.value as? String, "0/180m")

        // 2. Two sessions: one ended by going to the background, one by Back.
        let started = Date()
        open(app, novel)
        dragText(app, by: -200, hold: true) // the book is started: the Continue card shows later
        let probeFrame = probe(app).frame
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) || app.state == .runningBackgroundSuspended,
                      "precondition: the app went to the background")
        app.activate()
        // The reader never left the tree, and `activate()` returns while the system still zooms the app
        // in: it is back once the probe is where it was (a tap during the zoom may miss).
        XCTAssertTrue(waitUntil(timeout: 10) { self.probe(app).exists && self.probe(app).frame == probeFrame },
                      "precondition: the reader is back")
        showBars(app)
        back(app).tap()
        var elapsed = Date().timeIntervalSince(started)
        print("UITests.almanac: two sessions in \(Int(elapsed)) s")
        XCTAssertLessThan(elapsed, 240, "too slow to tell a lost or doubled session")

        // 3. The Library (k = 2): the line, the ribbon's ratio and "+N MIN TODAY", one N.
        // The line shows the first session's minutes until the second's write lands: wait for the bound.
        var n = -1
        XCTAssertTrue(waitUntil(timeout: 10) {
            n = self.statsMinutes(statsLine)
            return self.minutesInBound(n, sessions: 2, elapsed: elapsed)
        }, "\(n) minutes for 2 sessions in \(Int(elapsed)) s: \(statsLine.exists ? statsLine.label : "no line")")
        XCTAssertEqual(statsLine.label, "\(n) minutes of reading this week · 0 words saved.")
        XCTAssertEqual(streak.value as? String, "\(n)/180m")
        // "Today" is since local midnight: the sessions started (backdated by the head start) on an
        // earlier day count in the week but not today. Strict when the first one began today.
        let today = element(app, "continue_minutes_today")
        if Self.sessionsStartedToday(since: started) {
            XCTAssertTrue(today.isThere(within: 5), "+N MIN TODAY on the Continue card")
            XCTAssertEqual(today.label, "+\(n) MIN TODAY")
        } else {
            _ = today.isThere(within: 5)
            if today.exists {
                let m = Int(today.label.dropFirst().prefix { $0.isNumber }) ?? -1
                XCTAssertTrue((0...n).contains(m), "across midnight at most \(n) today: \(today.label)")
            }
            print("UITests.almanac: the sessions began before midnight; today: \(today.exists ? today.label : "none")")
        }
        screenshot(app, "library-summary")

        // 4. The Almanac (k = 2).
        openAlmanacTab(app)
        let minutes = element(app, "almanac_stat_minutes")
        XCTAssertTrue(minutes.isThere(within: 10), "the minutes block")
        XCTAssertEqual(minutes.label, "\(n) minutes")
        XCTAssertEqual(minutes.value as? String, "of 180 this week")
        XCTAssertEqual(element(app, "almanac_stat_pages").label, "\(2 * n) pages")
        let heatmap = element(app, "almanac_heatmap")
        scrollAlmanac(app, until: heatmap)
        XCTAssertTrue((heatmap.value as? String ?? "").hasSuffix(" · \(n) MIN"), "the heatmap: \(heatmap.value ?? "-")")
        let book = element(app, "almanac_book_0")
        scrollAlmanac(app, until: book)
        XCTAssertEqual(book.label, novel)
        XCTAssertEqual(book.value as? String, "\(n)M")
        let language = element(app, "almanac_lang_0")
        scrollAlmanac(app, until: language)
        XCTAssertEqual(language.label, "EN")
        XCTAssertEqual(language.value as? String, "\(n) MIN")
        screenshot(app, "almanac")
        rangeButton(app, "All time").tap()
        XCTAssertTrue(waitUntil(timeout: 3) { (minutes.value as? String) == "all time" },
                      "All time: \(minutes.value ?? "-")")

        // 5. A third session ended by going away, then the process killed the moment XCUITest reports
        // the app in the background (Review Focus 1). The tracker ends the session on UIKit's
        // did-enter-background and writes it at once: measured about 0.63 s after Home, before the
        // background is reported (about 1.0 s). Before that fix the write's task waited about 256 ms for
        // the main actor after SwiftUI's `.background` phase, and this kill lost the session.
        app.buttons["Library"].firstMatch.tap()
        open(app, novel)
        XCUIDevice.shared.press(.home)
        elapsed = Date().timeIntervalSince(started)
        sendToBackgroundAndTerminate(app, homePressed: true)
        XCTAssertLessThan(elapsed, 240, "too slow to tell a lost or doubled session")
        app = launch([])
        openAlmanacTab(app)
        // The minutes block's label after the relaunch (absent: the bound fails with m = -1).
        let relaunched = element(app, "almanac_stat_minutes")
        var m = -1
        XCTAssertTrue(waitUntil(timeout: 10) {
            m = relaunched.exists ? Int(relaunched.label.split(separator: " ").first ?? "") ?? -1 : -1
            return self.minutesInBound(m, sessions: 3, elapsed: elapsed)
        }, "\(m) minutes (-1: no minutes block) for 3 sessions in \(Int(elapsed)) s after the relaunch")
    }

    // MARK: - Helpers

    /// Whether a session begun at `started` less the 300 s head start began on today's local date (the
    /// app counts "today" from local midnight in the device's calendar, as here).
    static func sessionsStartedToday(since started: Date, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        calendar.isDate(started.addingTimeInterval(-300), inSameDayAs: now)
    }

    private func openAlmanacTab(_ app: XCUIApplication) {
        openTab(app, "Almanac", within: 10)
        XCTAssertTrue(element(app, "almanac_range").isThere(within: 10), "the Almanac tab opens")
    }

    /// The range picker's segment `label`.
    private func rangeButton(_ app: XCUIApplication, _ label: String) -> XCUIElement {
        element(app, "almanac_range").buttons[label].firstMatch
    }

    /// Short drags up on the Almanac until `target` is in the tree (at most six).
    private func scrollAlmanac(_ app: XCUIApplication, until target: XCUIElement) {
        let window = app.windows.firstMatch
        for _ in 0..<6 where !target.exists {
            window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
                .press(forDuration: 0.2, thenDragTo: window.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)))
        }
        XCTAssertTrue(target.exists, "precondition: \(target) in the tree")
    }

    /// N of "N minutes of reading this week · 0 words saved.", or -1.
    private func statsMinutes(_ line: XCUIElement) -> Int {
        guard line.exists, let match = line.label.firstMatch(of: /^(\d+) minutes? of reading this week/) else { return -1 }
        return Int(match.1) ?? -1
    }

    /// 5k ≤ n ≤ 5k + ⌊elapsed / 60⌋: each of k sessions has `-debugSessionHeadStart 300`'s 5 minutes.
    private func minutesInBound(_ n: Int, sessions k: Int, elapsed: TimeInterval) -> Bool {
        n >= 5 * k && n <= 5 * k + Int(elapsed / 60)
    }
}

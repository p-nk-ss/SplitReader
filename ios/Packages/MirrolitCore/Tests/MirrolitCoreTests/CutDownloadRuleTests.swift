import Testing
@testable import MirrolitCore

/// "A download the system cut starts again" as values (`CutDownloadRule`, spec D3 of
/// 2026-12-25-ios-app-activity): one test per line of the rule. The reader's paragraph downloads and
/// the Catalog carry out its decisions.
@Suite struct CutDownloadRuleTests {
    private typealias Rule = CutDownloadRule<String>

    @Test("a cut while away waits for the return")
    func cutWhileAwayWaits() {
        var rule = Rule()
        #expect(rule.handle(.cut("de", away: true)) == .wait)
        #expect(rule.waiting == ["de"])
    }

    @Test("a return starts every waiting download again, once each, in the order cut")
    func returnStartsEveryWaitingOnce() {
        var rule = Rule()
        rule.handle(.cut("fr", away: true))
        rule.handle(.cut("de", away: true))
        #expect(rule.handle(.returned) == .startAgain(["fr", "de"]))
        #expect(rule.waiting.isEmpty)
        #expect(rule.handle(.returned) == .none, "started twice")
    }

    @Test("cut on every trip to the background: it waits each time and every return starts it again")
    func noLimitAcrossTrips() {
        var rule = Rule()
        for trip in 1...3 {
            #expect(rule.handle(.cut("de", away: true)) == .wait, "trip \(trip)")
            #expect(rule.handle(.returned) == .startAgain(["de"]), "trip \(trip)")
        }
    }

    @Test("a cut arriving while not away starts again at once, once; the next such cut gives up")
    func cutWhileNotAwayOnce() {
        var rule = Rule()
        #expect(rule.handle(.cut("de", away: false)) == .startAgain(["de"]))
        #expect(rule.handle(.cut("de", away: false)) == .giveUp)
        #expect(rule.waiting.isEmpty)
    }

    @Test("cuts while away are not counted: after a return's restart, a cut while not away still starts again once")
    func awayCutsNotCounted() {
        var rule = Rule()
        rule.handle(.cut("de", away: true))
        rule.handle(.returned)
        #expect(rule.handle(.cut("de", away: false)) == .startAgain(["de"]))
        #expect(rule.handle(.cut("de", away: true)) == .wait, "a cut while away after the restart still waits")
        #expect(rule.handle(.returned) == .startAgain(["de"]))
        #expect(rule.handle(.cut("de", away: false)) == .giveUp)
    }

    @Test("a tap clears the count: the next cut while not away starts again once more")
    func tapClearsCount() {
        var rule = Rule()
        rule.handle(.cut("de", away: false))
        rule.handle(.tapped("de"))
        #expect(rule.handle(.cut("de", away: false)) == .startAgain(["de"]))
        #expect(rule.handle(.cut("de", away: false)) == .giveUp)
    }

    @Test("a tap on a waiting download clears its wait: the return does not start it a second time")
    func tapClearsWait() {
        var rule = Rule()
        rule.handle(.cut("de", away: true))
        rule.handle(.tapped("de"))
        #expect(rule.handle(.returned) == .none)
    }

    @Test("a forgotten download is not started by a return, and its count is cleared; the others are kept")
    func forgottenKey() {
        var rule = Rule()
        rule.handle(.cut("fr", away: true))
        rule.handle(.cut("de", away: true))
        rule.handle(.forgotten("fr"))
        #expect(rule.handle(.returned) == .startAgain(["de"]))

        rule.handle(.cut("it", away: false))
        rule.handle(.forgotten("it"))
        #expect(rule.handle(.cut("it", away: false)) == .startAgain(["it"]), "the count outlived the forget")
    }

    @Test("forgetting all: no return starts anything, every count is cleared")
    func forgottenAll() {
        var rule = Rule()
        rule.handle(.cut("fr", away: true))
        rule.handle(.cut("de", away: false))
        rule.handle(.forgottenAll)
        #expect(rule.handle(.returned) == .none)
        #expect(rule.handle(.cut("de", away: false)) == .startAgain(["de"]), "the count outlived the forget")
    }

    @Test("a return with nothing waiting decides nothing, also after a cut that started again at once")
    func returnWithNothingWaiting() {
        var rule = Rule()
        #expect(rule.handle(.returned) == .none)
        rule.handle(.cut("de", away: false))
        #expect(rule.handle(.returned) == .none)
    }

    @Test("keys are counted apart: one download giving up leaves another's restart")
    func keysApart() {
        var rule = Rule()
        rule.handle(.cut("fr", away: false))
        #expect(rule.handle(.cut("fr", away: false)) == .giveUp)
        #expect(rule.handle(.cut("de", away: false)) == .startAgain(["de"]))
    }
}

import Foundation
import Testing
@testable import MirrolitCore

/// The reader's banner rule as values (`TranslationBannerRule`): every rule the translation model
/// used to hold in its flags, R-A … R-J of the 2026-12-25 design, and the close. The model only
/// carries out the effects (the timer, the System check, the engine call).
@Suite struct TranslationBannerRuleTests {
    private typealias Rule = TranslationBannerRule

    private static let transient = TranslationState.transientError("Translation failed")
    private static let shownTransient = TranslationBanner.failed(
        message: "Translation failed", short: "Translation failed", persistent: false)
    private static let missingKey = TranslationState.error(message: "DeepL API key isn't set", persistent: true, short: "x")
    private static let shownMissingKey = TranslationBanner.failed(message: "DeepL API key isn't set", short: "x", persistent: true)
    private static let enDe = Rule.Pair(.english, .german)
    private static let needsEnDe = TranslationState.needsDownload(source: .english, target: .german, provider: .system)
    private static let enDeNeedsDownload = TranslationBanner.needsDownload(
        message: "System translation needs the English and German languages — tap Download")
    private static let enDeUnsupported = TranslationBanner.failed(
        message: "System (Apple) doesn't support EN→DE on this device — tap Switch translator",
        short: "System (Apple) doesn't support EN→DE", persistent: true)

    private static let shownTimedOut = TranslationBanner.failed(
        message: "System translation took too long to answer. Retry, or tap Switch translator.",
        short: "System translation took too long", persistent: false)

    private static func state(_ s: TranslationState, more: Bool = false, reset: Bool = false) -> Rule.Event {
        .engineState(s, moreTranslations: more, awaitingReset: reset)
    }

    private static func delayToken(_ effects: [Rule.Effect]) -> Int? {
        for case let .startPreparingDelay(token) in effects { return token }
        return nil
    }

    private static func checkToken(_ effects: [Rule.Effect]) -> Int? {
        for case let .checkSystemPair(_, token) in effects { return token }
        return nil
    }

    private static func asks(_ effects: [Rule.Effect]) -> [Rule.Ask] {
        effects.compactMap { if case let .askEngine(ask) = $0 { ask } else { nil } }
    }

    /// The needs-download banner for en→de, through the System check.
    private static func showNeedsDownload(_ rule: inout Rule) throws {
        let token = try #require(checkToken(rule.handle(state(needsEnDe))))
        rule.handle(.systemPairChecked(token: token, .supported))
        try #require(rule.banner == enDeNeedsDownload)
    }

    // MARK: - The banner's predicates

    @Test("persistent: a persistent failure and the needs-download card; failing: Preparing, any failure, needs-download")
    func predicates() {
        let all: [TranslationBanner] = [.none, .preparing(nil), .preparing(40), .translating(0), .translating(50),
                                        Self.shownTransient, Self.shownMissingKey, Self.enDeNeedsDownload]
        #expect(all.filter(\.isPersistent) == [Self.shownMissingKey, Self.enDeNeedsDownload])
        #expect(all.filter(\.isFailing) == [.preparing(nil), .preparing(40), Self.shownTransient, Self.shownMissingKey,
                                             Self.enDeNeedsDownload])
    }

    // MARK: - R-A Preparing translation…

    @Test("a download's progress below 1 shows Preparing at once, a fetch's too")
    func preparingForAProgress() {
        var rule = Rule()
        #expect(rule.handle(Self.state(.downloadingModel(0.426))) == [.banner(.preparing(42))])
        #expect(rule.banner == .preparing(42))
        #expect(rule.handle(Self.state(.fetchingModel(0.5))) == [.banner(.preparing(50))])
        #expect(rule.handle(Self.state(.downloadingModel(-0.2))) == [.banner(.preparing(0))])
    }

    @Test("an unknown progress shows Preparing only after the delay, and only if the engine still prepares")
    func preparingAfterTheDelay() throws {
        for progress: Float? in [nil, 1, .nan, .infinity] {
            var rule = Rule()
            rule.handle(Self.state(.translating(0)))
            let effects = rule.handle(Self.state(.downloadingModel(progress)))
            let token = try #require(Self.delayToken(effects), "\(String(describing: progress)): \(effects)")
            #expect(effects == [.startPreparingDelay(token: token)])
            #expect(rule.banner == .translating(0), "shown before the delay")

            #expect(rule.handle(.preparingDelayElapsed(token: token, engineNow: .downloadingModel(nil)))
                == [.cancelPreparingDelay, .banner(.preparing(nil))])
            #expect(rule.banner == .preparing(nil))
        }
    }

    @Test("the delay over, a state the engine has already left shows nothing; the delay watches again while the rule still says downloadingModel")
    func preparingDecidedByTheEngine() throws {
        var rule = Rule()
        rule.handle(Self.state(.translating(0)))
        let token = try #require(Self.delayToken(rule.handle(Self.state(.downloadingModel(nil)))))

        #expect(rule.handle(.preparingDelayElapsed(token: token, engineNow: .idle)) == [.startPreparingDelay(token: token)])
        #expect(rule.banner == .translating(0), "the engine is idle, not preparing")
        #expect(rule.handle(.preparingDelayElapsed(token: token, engineNow: nil)) == [.startPreparingDelay(token: token)])

        // The engine back in `downloadingModel`, the states between skipped: an equal state starts
        // nothing new, the running delay decides.
        #expect(rule.handle(Self.state(.downloadingModel(nil))) == [])
        #expect(rule.handle(.preparingDelayElapsed(token: token, engineNow: .downloadingModel(nil)))
            == [.cancelPreparingDelay, .banner(.preparing(nil))])
    }

    @Test("an installed pack never shows Preparing: a state that ends before the delay cancels it, and its late end is ignored")
    func installedPackNeverPreparing() throws {
        var rule = Rule()
        rule.handle(Self.state(.translating(50)))
        let token = try #require(Self.delayToken(rule.handle(Self.state(.downloadingModel(nil)))))
        #expect(rule.handle(Self.state(.downloadingModel(nil), more: true)) == [], "a second delay")

        #expect(rule.handle(Self.state(.translating(60))) == [.cancelPreparingDelay, .banner(.translating(60))])
        #expect(rule.handle(.preparingDelayElapsed(token: token, engineNow: .downloadingModel(nil))) == [])
        #expect(rule.banner == .translating(60))

        // The next wait has a delay of its own.
        let next = try #require(Self.delayToken(rule.handle(Self.state(.downloadingModel(nil)))))
        #expect(next != token)
        #expect(rule.handle(.preparingDelayElapsed(token: token, engineNow: .downloadingModel(nil))) == [])
        #expect(rule.handle(.preparingDelayElapsed(token: next, engineNow: .downloadingModel(nil)))
            == [.cancelPreparingDelay, .banner(.preparing(nil))])
    }

    /// States that write no banner when they arrive. The engine publishes only `.needsDownload` among
    /// them as its state (before the System check answers); `.partial` and `.fallbackNotice` reach the
    /// rule only through the model's own values.
    private static let silentStates: [TranslationState] = [
        needsEnDe,
        .partial(index: 0, text: "t", note: nil),
        .fallbackNotice(requested: .system, servedBy: .bergamot, reason: .unsupportedPair),
    ]

    private static func writesBanner(_ effects: [Rule.Effect]) -> Bool {
        effects.contains { if case .banner = $0 { true } else { false } }
    }

    /// The delay ends by itself when the rule's state has left `downloadingModel` for a state that
    /// writes no banner: it is over, and the next wait has a delay of its own — no banner write needed
    /// in between.
    @Test("a delay that ended by itself on a state without a banner lets the next wait start its own",
          arguments: silentStates)
    func delayEndedBySilentState(silent: TranslationState) throws {
        var rule = Rule()
        let token = try #require(Self.delayToken(rule.handle(Self.state(.downloadingModel(nil)))))
        let silentEffects = rule.handle(Self.state(silent))
        #expect(!Self.writesBanner(silentEffects) && !silentEffects.contains(.cancelPreparingDelay),
                "a silent state wrote a banner or ended the delay: \(silentEffects)")
        #expect(rule.handle(.preparingDelayElapsed(token: token, engineNow: .downloadingModel(nil))) == [])
        #expect(rule.banner == .none)

        let effects = rule.handle(Self.state(.downloadingModel(nil)))
        let next = try #require(Self.delayToken(effects), "no delay for the next wait: \(effects)")
        #expect(effects == [.startPreparingDelay(token: next)])
        #expect(next != token)
        #expect(rule.handle(.preparingDelayElapsed(token: next, engineNow: .downloadingModel(nil)))
            == [.cancelPreparingDelay, .banner(.preparing(nil))])
        #expect(rule.banner == .preparing(nil))
    }

    @Test("a delay still running when the wait comes back after a silent state is the only one, and decides",
          arguments: silentStates)
    func delayRunningThroughSilentState(silent: TranslationState) throws {
        var rule = Rule()
        let token = try #require(Self.delayToken(rule.handle(Self.state(.downloadingModel(nil)))))
        rule.handle(Self.state(silent))
        #expect(rule.handle(Self.state(.downloadingModel(nil))) == [], "a second delay while one runs")
        #expect(rule.handle(.preparingDelayElapsed(token: token, engineNow: .downloadingModel(nil)))
            == [.cancelPreparingDelay, .banner(.preparing(nil))])
    }

    @Test("after a delay ended by itself, an installed pack still never shows Preparing", arguments: silentStates)
    func delayEndedBySilentStateThenInstalledPack(silent: TranslationState) throws {
        var rule = Rule()
        let token = try #require(Self.delayToken(rule.handle(Self.state(.downloadingModel(nil)))))
        rule.handle(Self.state(silent))
        rule.handle(.preparingDelayElapsed(token: token, engineNow: .idle))
        let next = try #require(Self.delayToken(rule.handle(Self.state(.downloadingModel(nil)))))
        #expect(rule.handle(Self.state(.translating(40))) == [.cancelPreparingDelay, .banner(.translating(40))])
        #expect(rule.handle(.preparingDelayElapsed(token: next, engineNow: .downloadingModel(nil))) == [])
        #expect(rule.handle(.preparingDelayElapsed(token: token, engineNow: .downloadingModel(nil))) == [])
        #expect(rule.banner == .translating(40))
    }

    @Test("a delay that ended by itself before a reset is not revived by a late end after it", arguments: silentStates)
    func delayEndedBySilentStateThenReset(silent: TranslationState) throws {
        var rule = Rule()
        let token = try #require(Self.delayToken(rule.handle(Self.state(.downloadingModel(nil)))))
        rule.handle(Self.state(silent))
        rule.handle(.preparingDelayElapsed(token: token, engineNow: .downloadingModel(nil)))
        #expect(!rule.handle(.reset).contains(.cancelPreparingDelay), "a reset cancelled a delay")
        // The new pair's engine prepares: the old delay's end (again) shows nothing, only its own does.
        let next = try #require(Self.delayToken(rule.handle(Self.state(.downloadingModel(nil)))))
        #expect(next != token)
        #expect(rule.handle(.preparingDelayElapsed(token: token, engineNow: .downloadingModel(nil))) == [])
        #expect(rule.banner == .none)
        #expect(rule.handle(.preparingDelayElapsed(token: next, engineNow: .downloadingModel(nil)))
            == [.cancelPreparingDelay, .banner(.preparing(nil))])
    }

    // MARK: - R-B The background rule (R7)

    @Test("away, a failure is neither shown nor retried; the return retries; then one failure is retried, the next shown")
    func cutFailureRule() {
        var rule = Rule()
        rule.handle(Self.state(.translating(0)))
        #expect(rule.handle(.backgrounded) == [])

        #expect(rule.handle(Self.state(Self.transient)) == [.banner(.none)])

        #expect(rule.handle(.foregrounded) == [.askEngine(.retry)], "the return asks the engine to retry")
        #expect(rule.handle(.foregrounded) == [], "a second return")

        rule.handle(Self.state(.translating(0)))
        #expect(rule.handle(Self.state(Self.transient)) == [.banner(.none), .askEngine(.retry)],
                "the first failure after the return")

        rule.handle(Self.state(.translating(0)))
        #expect(rule.handle(Self.state(Self.transient)) == [.banner(Self.shownTransient)], "the next is shown, no loop")
    }

    @Test("a hidden failure retried, then the identical failure with no state between: shown; a Retry that ends idle clears it")
    func identicalFailureAfterSilentRetry() {
        var rule = Rule()
        rule.handle(Self.state(.translating(0)))
        rule.handle(.backgrounded)
        rule.handle(.foregrounded)
        rule.handle(Self.state(.translating(0)))

        #expect(rule.handle(Self.state(Self.transient)) == [.banner(.none), .askEngine(.retry)])
        #expect(rule.handle(Self.state(Self.transient)) == [.banner(Self.shownTransient)], "the same state again counts")

        #expect(rule.handle(.retry).last == .askEngine(.retry))
        #expect(rule.handle(Self.state(.idle)) == [.banner(.none)])
    }

    @Test("a return from inactive asks nothing; from the background it asks, and the next failure is retried once")
    func returnsFromInactiveAndBackground() {
        var rule = Rule()
        rule.handle(Self.state(Self.transient))
        #expect(rule.banner == Self.shownTransient)
        #expect(rule.handle(.foregrounded) == [], "a return from inactive retried")
        #expect(rule.banner == Self.shownTransient, "the shown failure waits for Retry")

        rule.handle(.backgrounded)
        #expect(rule.handle(.foregrounded) == [.askEngine(.retry)])
        #expect(rule.handle(Self.state(Self.transient)) == [.banner(.none), .askEngine(.retry)])
        #expect(rule.handle(Self.state(Self.transient)) == [.banner(Self.shownTransient)])
    }

    @Test("a second trip to the background before the flag is spent: away again, a failure is hidden and not retried; the real return retries")
    func secondTripAway() {
        var rule = Rule()
        rule.handle(Self.state(.translating(0)))
        rule.handle(.backgrounded)
        #expect(rule.handle(.foregrounded) == [.askEngine(.retry)])
        rule.handle(.backgrounded)

        #expect(rule.handle(Self.state(Self.transient)) == [.banner(.none)], "a failure while away again was retried")
        #expect(rule.handle(.foregrounded) == [.askEngine(.retry)], "the second return asks the engine to retry")
    }

    @Test("after the background, a new translation clears the flag: a later failure shows at once")
    func translationClearsTheFlag() {
        var rule = Rule()
        rule.handle(.backgrounded)
        rule.handle(Self.state(.translating(50), more: true))
        #expect(rule.handle(.foregrounded) == [], "the flag outlived a translation made while away")
        #expect(rule.handle(Self.state(Self.transient)) == [.banner(Self.shownTransient)])
    }

    @Test("a progress plus a transient error in one state shows the error: the new translation clears the flag first")
    func translationAndFailureInOneState() {
        var rule = Rule()
        rule.handle(.backgrounded)
        rule.handle(.foregrounded)
        #expect(rule.handle(Self.state(Self.transient, more: true)) == [.banner(Self.shownTransient)])
    }

    @Test("after the background, a persistent failure is shown and spends the flag")
    func persistentFailureShown() {
        var rule = Rule()
        rule.handle(.backgrounded)
        #expect(rule.handle(Self.state(Self.missingKey)) == [.banner(Self.shownMissingKey)])
        #expect(rule.handle(.foregrounded) == [], "the flag outlived a shown failure")
    }

    @Test("the system's cut of the book pair's download is retried, never shown", arguments: [false, true])
    func systemCutOfSegmentDownload(returnFirst: Bool) {
        var rule = Rule()
        rule.handle(Self.state(.downloadingModel(0.3)))
        rule.handle(.backgrounded)
        if returnFirst { #expect(rule.handle(.foregrounded) == [.askEngine(.retry)]) }

        let effects = rule.handle(Self.state(Self.transient))

        if returnFirst {
            #expect(effects == [.banner(.none), .askEngine(.retry)])
        } else {
            #expect(effects == [.banner(.none)], "retried while away")
            #expect(rule.handle(.foregrounded) == [.askEngine(.retry)])
        }
    }

    @Test("a System banner does not spend the background flag")
    func systemBannerKeepsTheFlag() throws {
        var rule = Rule()
        rule.handle(Self.state(.translating(0)))
        rule.handle(.backgrounded)
        try Self.showNeedsDownload(&rule)

        #expect(rule.handle(.foregrounded) == [.askEngine(.retry)])
        rule.handle(Self.state(.translating(0)))
        #expect(rule.handle(Self.state(Self.transient)) == [.banner(.none), .askEngine(.retry)],
                "the flag was spent by the System banner")
    }

    // MARK: - R-C A relaunch keeps a persistent banner

    @Test("Retry on a persistent failure keeps it through the relaunch; a transient one gives way", arguments: [true, false])
    func retryKeepsAPersistentBanner(persistent: Bool) {
        var rule = Rule()
        let failure = TranslationState.error(message: "M", persistent: persistent, short: "S")
        let shown = TranslationBanner.failed(message: "M", short: "S", persistent: persistent)
        rule.handle(Self.state(failure))

        let asked = rule.handle(.retry)
        let relaunch = rule.handle(Self.state(.translating(0)))

        if persistent {
            #expect(asked == [.askEngine(.retry)])
            #expect(relaunch == [])
            #expect(rule.banner == shown)
            #expect(rule.handle(Self.state(failure)) == [.banner(shown)], "the same answer is written again")
        } else {
            #expect(relaunch == [.banner(.translating(0))])
        }
    }

    @Test("Retry or a chapter fill on the needs-download card keeps it through the relaunch", arguments: [false, true])
    func relaunchKeepsTheNeedsDownloadCard(fill: Bool) throws {
        var rule = Rule()
        try Self.showNeedsDownload(&rule)

        #expect(rule.handle(fill ? .fillChapter : .retry) == (fill ? [] : [.askEngine(.retry)]))
        #expect(rule.handle(Self.state(.translating(0))) == [])
        #expect(rule.banner == Self.enDeNeedsDownload)
        let token = try #require(Self.checkToken(rule.handle(Self.state(Self.needsEnDe))))
        #expect(rule.handle(.systemPairChecked(token: token, .supported)) == [.banner(Self.enDeNeedsDownload)])
    }

    @Test("a chapter fill on a persistent failure keeps it; on a transient one or none it keeps nothing")
    func fillKeepsOnlyAPersistentBanner() {
        var rule = Rule()
        rule.handle(Self.state(Self.missingKey))
        #expect(rule.handle(.fillChapter) == [])
        #expect(rule.handle(Self.state(.translating(0))) == [])
        #expect(rule.banner == Self.shownMissingKey)

        var transient = Rule()
        transient.handle(Self.state(Self.transient))
        transient.handle(.fillChapter)
        #expect(transient.handle(Self.state(.translating(0))) == [.banner(.translating(0))])
    }

    @Test("the keep lasts for the relaunch's first state only")
    func keepSpentByTheFirstState() {
        var rule = Rule()
        rule.handle(Self.state(Self.missingKey))
        rule.handle(.retry)
        #expect(rule.handle(Self.state(.translating(10))) == [.banner(.translating(10))])
        #expect(rule.handle(Self.state(.translating(0))) == [.banner(.translating(0))])
    }

    // MARK: - R-D System's check

    @Test("a needs-download state is checked: supported is the needs-download card with its pair, unsupported the persistent failure")
    func systemCheck() throws {
        var rule = Rule()
        let effects = rule.handle(Self.state(Self.needsEnDe))
        let token = try #require(Self.checkToken(effects))
        #expect(effects == [.checkSystemPair(Self.enDe, token: token)])
        #expect(rule.banner == .none, "shown before the check")

        #expect(rule.handle(.systemPairChecked(token: token, .supported)) == [.banner(Self.enDeNeedsDownload)])
        #expect(rule.needsDownloadPair == Self.enDe)

        let again = try #require(Self.checkToken(rule.handle(.retry) + rule.handle(Self.state(Self.needsEnDe))))
        #expect(rule.handle(.systemPairChecked(token: again, .unsupported)) == [.banner(Self.enDeUnsupported)])
        #expect(rule.needsDownloadPair == nil, "a sheet that could never succeed")
    }

    @Test("a pair installed since the engine asked is tried once; the same answer again is the card, no loop")
    func installedMeanwhileRetriedOnce() throws {
        var rule = Rule()
        let first = try #require(Self.checkToken(rule.handle(Self.state(Self.needsEnDe))))
        #expect(rule.handle(.systemPairChecked(token: first, .installed)) == [.askEngine(.languageReady(.english))])
        #expect(rule.banner == .none)

        let second = try #require(Self.checkToken(rule.handle(Self.state(Self.needsEnDe))), "the same state after the ask counts")
        #expect(rule.handle(.systemPairChecked(token: second, .installed)) == [.banner(Self.enDeNeedsDownload)])
    }

    /// The one retry is spent until a translation arrives, a reset, the reader's own Retry, or the
    /// sheet finding the pair installed.
    @Test("the spent System retry comes back at its four reset points", arguments: ["retry", "sheet", "reset", "translation"])
    func systemRetryResetPoints(point: String) throws {
        var rule = Rule()
        let first = try #require(Self.checkToken(rule.handle(Self.state(Self.needsEnDe))))
        rule.handle(.systemPairChecked(token: first, .installed))

        switch point {
        case "retry": rule.handle(.retry)
        case "sheet": #expect(rule.handle(.systemDownloadFinished(Self.enDe, .installed)) == [.askEngine(.languageReady(.english))])
        case "reset": rule.handle(.reset)
        default: rule.handle(Self.state(.translating(0), more: true))
        }

        let next = try #require(Self.checkToken(rule.handle(Self.state(Self.needsEnDe))))
        #expect(rule.handle(.systemPairChecked(token: next, .installed)) == [.askEngine(.languageReady(.english))],
                "\(point) left the retry spent")
    }

    @Test("a check answered after the engine moved on, or after a newer check, is dropped")
    func staleSystemCheck() throws {
        var rule = Rule()
        let token = try #require(Self.checkToken(rule.handle(Self.state(Self.needsEnDe))))
        rule.handle(Self.state(.translating(0)))
        #expect(rule.handle(.systemPairChecked(token: token, .supported)) == [])
        #expect(rule.banner == .translating(0))

        let old = try #require(Self.checkToken(rule.handle(Self.state(Self.needsEnDe))))
        let enFr = TranslationState.needsDownload(source: .english, target: .french, provider: .system)
        let new = try #require(Self.checkToken(rule.handle(Self.state(enFr))))
        #expect(rule.handle(.systemPairChecked(token: old, .supported)) == [])
        #expect(rule.handle(.systemPairChecked(token: new, .supported)) == [.banner(.needsDownload(
            message: "System translation needs the English and French languages — tap Download"))])
        #expect(rule.needsDownloadPair == Rule.Pair(.english, .french))
    }

    @Test("iOS's sheet done: installed asks the engine; unsupported is the failure only for the card's pair")
    func systemDownloadFinished() throws {
        var rule = Rule()
        try Self.showNeedsDownload(&rule)
        #expect(rule.handle(.systemDownloadFinished(Rule.Pair(.german, .russian), .unsupported)) == [], "a paragraph's pair")
        #expect(rule.handle(.systemDownloadFinished(Self.enDe, .unsupported)) == [.banner(Self.enDeUnsupported)])
        #expect(rule.needsDownloadPair == nil)
        #expect(rule.handle(.systemDownloadFinished(Self.enDe, .installed)) == [.askEngine(.languageReady(.english))])
    }

    @Test("the languages arriving drop a keep: the relaunch's first state shows")
    func languagesArrivingDropTheKeep() throws {
        var rule = Rule()
        try Self.showNeedsDownload(&rule)
        rule.handle(.retry)
        rule.handle(.systemDownloadFinished(Self.enDe, .installed))
        #expect(rule.handle(Self.state(.translating(0))) == [.banner(.translating(0))])
    }

    // MARK: - R-F A language, provider or key change

    @Test("a reset clears every flag and keeps the old banner until the first state after it")
    func resetClearsTheFlags() throws {
        var rule = Rule()
        try Self.showNeedsDownload(&rule)
        let pending = try #require(Self.checkToken(rule.handle(.retry) + rule.handle(Self.state(Self.needsEnDe))))
        rule.handle(.retry)  // keeps the card through a relaunch

        #expect(rule.handle(.reset) == [.cancelSystemCheck])
        #expect(rule.banner == Self.enDeNeedsDownload, "the old banner stays until the engine answers")
        #expect(rule.needsDownloadPair == nil, "a Download for the old pair")
        #expect(rule.handle(.systemPairChecked(token: pending, .supported)) == [], "the old pair's check")
        #expect(rule.handle(Self.state(.translating(0))) == [.banner(.translating(0))], "the keep outlived the reset")
    }

    @Test("after a reset, the same state as before still counts: the same needs-download state asks about its pair again")
    func resetThenTheSameState() throws {
        var rule = Rule()
        try Self.showNeedsDownload(&rule)
        rule.handle(.reset)
        #expect(Self.checkToken(rule.handle(Self.state(Self.needsEnDe))) != nil)

        var idle = Rule()
        idle.handle(Self.state(.idle))
        idle.handle(.reset)
        #expect(idle.handle(Self.state(.idle)) == [.banner(.none)])
    }

    @Test("a reset leaves the background flag as it was")
    func resetKeepsTheBackgroundFlag() {
        var rule = Rule()
        rule.handle(.backgrounded)
        rule.handle(.reset)
        #expect(rule.handle(Self.state(Self.transient)) == [.banner(.none)])
        #expect(rule.handle(.foregrounded) == [.askEngine(.retry)])
    }

    /// Today's model does not cancel its preparing timer on a reset: when it ends, the engine's own
    /// state then decides (that is the new pair's once the engine took the reset).
    @Test("a preparing delay pending at a reset still ends by the engine's state")
    func resetKeepsAPendingDelay() throws {
        var rule = Rule()
        let token = try #require(Self.delayToken(rule.handle(Self.state(.downloadingModel(nil)))))
        #expect(rule.handle(.reset) == [])
        #expect(rule.handle(.preparingDelayElapsed(token: token, engineNow: .downloadingModel(nil)))
            == [.cancelPreparingDelay, .banner(.preparing(nil))])
    }

    // MARK: - R-J Failing and recovered (the word lookup asks again)

    @Test("the recovery: only after a failure, never under a failing banner or an awaited reset, only with more translations")
    func recovery() {
        func afterFailure(_ banner: TranslationState?) -> Rule {
            var rule = Rule()
            rule.handle(Self.state(Self.transient))
            if let banner { rule.handle(Self.state(banner)) }
            return rule
        }
        var rule = afterFailure(.translating(40))
        #expect(rule.failing)
        #expect(rule.handle(Self.state(.translating(40), more: true)) == [.recovered], "a recovery")
        #expect(!rule.failing)
        #expect(rule.handle(Self.state(.translating(50), more: true)) == [.banner(.translating(50))], "recovered once")

        rule = afterFailure(.idle)
        #expect(rule.handle(Self.state(.idle, more: true)).contains(.recovered))

        var healthy = Rule()
        healthy.handle(Self.state(.translating(0)))
        #expect(!healthy.failing)
        #expect(!healthy.handle(Self.state(.translating(0), more: true)).contains(.recovered), "never failed")

        rule = afterFailure(.translating(0))
        #expect(rule.handle(Self.state(.translating(0), more: true, reset: true)) == [], "a reset awaited")
        #expect(rule.failing)
        #expect(rule.handle(Self.state(.translating(0))) == [], "no new translation")
        #expect(rule.failing)

        rule = afterFailure(nil)
        #expect(rule.handle(Self.state(Self.transient, more: true)) == [], "under the failure banner")
        #expect(rule.failing)
    }

    @Test("Preparing, the needs-download card and a hidden background failure make the reader failing")
    func failingBanners() throws {
        var preparing = Rule()
        preparing.handle(Self.state(.downloadingModel(0.1)))
        #expect(preparing.failing)
        #expect(!preparing.handle(Self.state(.downloadingModel(0.2), more: true)).contains(.recovered), "under Preparing")

        var system = Rule()
        try Self.showNeedsDownload(&system)
        #expect(system.failing)

        var hidden = Rule()
        hidden.handle(.backgrounded)
        hidden.handle(Self.state(Self.transient))
        #expect(hidden.banner == .none)
        #expect(hidden.failing)
        #expect(hidden.handle(Self.state(.translating(0), more: true)).contains(.recovered))
    }

    // MARK: - Close

    @Test("the close writes the empty banner, cancels the delay and the check, forgets every flag, and ignores events until opened again")
    func close() throws {
        var rule = Rule()
        try Self.showNeedsDownload(&rule)
        let check = try #require(Self.checkToken(rule.handle(.retry) + rule.handle(Self.state(Self.needsEnDe))))
        let delay = try #require(Self.delayToken(rule.handle(Self.state(.downloadingModel(nil)))))
        rule.handle(.retry)  // a keep
        rule.handle(.backgrounded)  // the background flag

        #expect(rule.handle(.closed) == [.cancelPreparingDelay, .cancelSystemCheck, .banner(.none)])
        #expect(rule.banner == .none)
        #expect(rule.needsDownloadPair == nil)
        #expect(!rule.failing)

        let ignored: [Rule.Event] = [
            Self.state(Self.transient), .preparingDelayElapsed(token: delay, engineNow: .downloadingModel(nil)),
            .systemPairChecked(token: check, .supported), .retry, .fillChapter, .reset, .backgrounded, .foregrounded,
            .resignedActive, .systemSheet(open: true), .systemPairsAnswered(token: check, [Self.enDe: .installed]),
            .retryRunElapsed(token: check), .systemDownloadFinished(Self.enDe, .supported),
            .systemDownloadFinished(Self.enDe, .installed), .closed,
        ]
        for event in ignored { #expect(rule.handle(event) == [], "\(event)") }
        #expect(rule.banner == .none)

        // Opened again: a fresh rule (no background flag, no keep).
        #expect(rule.handle(.opened) == [])
        #expect(rule.handle(Self.state(Self.transient)) == [.banner(Self.shownTransient)])
        rule.handle(Self.state(Self.missingKey))
        rule.handle(.retry)
        rule.handle(.closed)
        rule.handle(.opened)
        #expect(rule.handle(Self.state(.translating(0))) == [.banner(.translating(0))])
    }

    @Test("the close writes the empty banner even when none shows")
    func closeWritesEvenNone() {
        var rule = Rule()
        #expect(rule.handle(.closed) == [.banner(.none)])
        var opened = Rule()
        #expect(opened.handle(.opened) == [], "opening an open rule")
        #expect(opened.handle(Self.state(.translating(3))) == [.banner(.translating(3))])
    }

    @Test("a delay or check from before the close never matches one started after the next open")
    func tokensOutliveTheClose() throws {
        var rule = Rule()
        let delay = try #require(Self.delayToken(rule.handle(Self.state(.downloadingModel(nil)))))
        rule.handle(.closed)
        rule.handle(.opened)
        let check = try #require(Self.checkToken(rule.handle(Self.state(Self.needsEnDe))))
        let next = try #require(Self.delayToken(rule.handle(Self.state(.downloadingModel(nil)))))
        #expect(rule.handle(.preparingDelayElapsed(token: delay, engineNow: .downloadingModel(nil))) == [])
        #expect(check != delay && next != delay)
    }

    // MARK: - R-K Waiting for System's languages

    private static let enDeWaiting = TranslationBanner.needsDownload(
        message: "The English and German languages aren't downloaded yet. If iOS is downloading them, "
            + "translation starts by itself when they are ready; if not, tap Download.", waiting: true)
    private static let ruDe = Rule.Pair(.russian, .german)

    private static func waitToken(_ effects: [Rule.Effect]) -> Int? {
        for case let .waitForSystemPairs(_, token, _) in effects { return token }
        return nil
    }

    /// The card, then iOS's sheet closed with the languages still missing. Returns the wait's token.
    private static func startWaiting(_ rule: inout Rule, _ answer: Rule.SystemAnswer = .supported) throws -> Int {
        try showNeedsDownload(&rule)
        rule.handle(.systemSheet(open: true))
        rule.handle(.systemSheet(open: false))
        let effects = rule.handle(.systemDownloadFinished(enDe, answer))
        let token = try #require(waitToken(effects), "\(effects)")
        #expect(effects == [.banner(enDeWaiting), .waitForSystemPairs([enDe], token: token, after: .seconds(5))])
        return token
    }

    @Test("the sheet closed with the languages still missing says so and asks the system again and again, until they are here",
          arguments: [Rule.SystemAnswer.supported, .noAnswer])
    func waitsForTheLanguages(answer: TranslationBannerRule.SystemAnswer) throws {
        var rule = Rule()
        let first = try Self.startWaiting(&rule, answer)
        #expect(rule.banner == Self.enDeWaiting)
        #expect(rule.banner.isPersistent && rule.banner.isFailing)
        #expect(rule.needsDownloadPair == Self.enDe, "Download again")

        let again = rule.handle(.systemPairsAnswered(token: first, [Self.enDe: answer]))
        let second = try #require(Self.waitToken(again))
        #expect(again == [.waitForSystemPairs([Self.enDe], token: second, after: .seconds(5))], "the banner written for nothing")
        #expect(second != first)
        #expect(rule.handle(.systemPairsAnswered(token: first, [Self.enDe: .installed])) == [], "an old answer")

        #expect(rule.handle(.systemPairsAnswered(token: second, [Self.enDe: .installed])) == [.askEngine(.languageReady(.english))])
        #expect(rule.handle(Self.state(.translating(0))) == [.banner(.translating(0))])
        #expect(rule.handle(.foregrounded) == [], "still waiting")
    }

    @Test("while waiting, a pair the system turns out not to translate is the persistent failure, and the wait ends")
    func waitEndsUnsupported() throws {
        var rule = Rule()
        let token = try Self.startWaiting(&rule)
        #expect(rule.handle(.systemPairsAnswered(token: token, [Self.enDe: .unsupported])) == [.banner(Self.enDeUnsupported)])
        rule.handle(.resignedActive)
        #expect(rule.handle(.foregrounded) == [])
    }

    @Test("no question while the app is not active or a sheet is open; the return asks at once, a closed sheet after the interval")
    func waitPauses() throws {
        var rule = Rule()
        let token = try Self.startWaiting(&rule)
        #expect(rule.handle(.resignedActive) == [.cancelSystemWait])
        #expect(rule.handle(.systemPairsAnswered(token: token, [Self.enDe: .installed])) == [], "an answer while not active")
        let back = rule.handle(.foregrounded)
        #expect(back == [.waitForSystemPairs([Self.enDe], token: try #require(Self.waitToken(back)), after: .zero)])

        #expect(rule.handle(.systemSheet(open: true)) == [.cancelSystemWait])
        rule.handle(.resignedActive)
        #expect(Self.waitToken(rule.handle(.foregrounded)) == nil, "asked under the sheet")
        let closed = rule.handle(.systemSheet(open: false))
        #expect(closed == [.waitForSystemPairs([Self.enDe], token: try #require(Self.waitToken(closed)), after: .seconds(5))])
    }

    /// The sheet's end can be told while the app is not active: nothing is asked until it is.
    @Test("a sheet that ends while the app is away starts its wait at the return; the card stays through the return's relaunch")
    func sheetEndsAway() throws {
        var rule = Rule()
        try Self.showNeedsDownload(&rule)
        rule.handle(.backgrounded)
        #expect(rule.handle(.systemDownloadFinished(Self.enDe, .supported)) == [.banner(Self.enDeWaiting)])
        let back = rule.handle(.foregrounded)
        #expect(back.first == .askEngine(.retry))
        #expect(Self.waitToken(back) != nil)
        #expect(rule.handle(Self.state(.translating(0))) == [], "the waiting card blinks at every return")
        let check = try #require(Self.checkToken(rule.handle(Self.state(Self.needsEnDe))))
        #expect(rule.handle(.systemPairChecked(token: check, .supported)) == [.banner(Self.enDeWaiting)])
    }

    @Test("a paragraph's pair is waited for without touching the banner, beside the card's own")
    func paragraphPairWaits() throws {
        var rule = Rule()
        rule.handle(Self.state(.idle))
        let effects = rule.handle(.systemDownloadFinished(Self.ruDe, .supported))
        let token = try #require(Self.waitToken(effects))
        #expect(effects == [.waitForSystemPairs([Self.ruDe], token: token, after: .seconds(5))])
        #expect(rule.banner == .none)

        try Self.showNeedsDownload(&rule)
        let both = rule.handle(.systemDownloadFinished(Self.enDe, .supported))
        let next = try #require(Self.waitToken(both))
        #expect(both == [.banner(Self.enDeWaiting), .cancelSystemWait,
                         .waitForSystemPairs([Self.ruDe, Self.enDe], token: next, after: .seconds(5))])
        let one = rule.handle(.systemPairsAnswered(token: next, [Self.ruDe: .installed, Self.enDe: .supported]))
        #expect(one == [.askEngine(.languageReady(.russian)),
                        .waitForSystemPairs([Self.enDe], token: try #require(Self.waitToken(one)), after: .seconds(5))])
    }

    /// The check left without an answer. Returns the token of the next question.
    private static func showTimedOut(_ rule: inout Rule) throws -> Int {
        let check = try #require(checkToken(rule.handle(state(needsEnDe))))
        let effects = rule.handle(.systemPairChecked(token: check, .noAnswer))
        let token = try #require(waitToken(effects), "\(effects)")
        #expect(effects == [.banner(shownTimedOut), .waitForSystemPairs([enDe], token: token, after: .seconds(5))])
        return token
    }

    @Test("no answer to the check: it took too long, never unsupported or a download offer; a pair waited for goes on waiting")
    func checkWithoutAnswer() throws {
        var rule = Rule()
        try Self.showNeedsDownload(&rule)
        rule.handle(.retry)
        let check = try #require(Self.checkToken(rule.handle(Self.state(Self.needsEnDe))))
        rule.handle(.systemPairChecked(token: check, .noAnswer))
        #expect(rule.banner == Self.shownTimedOut)
        #expect(rule.needsDownloadPair == nil, "a Download for a card that is gone")

        var waiting = Rule()
        _ = try Self.startWaiting(&waiting)
        waiting.handle(.backgrounded)
        waiting.handle(.foregrounded)
        let again = try #require(Self.checkToken(waiting.handle(Self.state(Self.needsEnDe))))
        #expect(waiting.handle(.systemPairChecked(token: again, .noAnswer)) == [.banner(Self.enDeWaiting)])
    }

    @Test("after no answer the system is asked again; its late answer decides",
          arguments: [Rule.SystemAnswer.installed, .supported, .unsupported])
    func lateAnswer(answer: TranslationBannerRule.SystemAnswer) throws {
        var rule = Rule()
        let first = try Self.showTimedOut(&rule)
        #expect(rule.waitingPairs.isEmpty, "a pair whose sheet never closed is not waited for")
        let again = rule.handle(.systemPairsAnswered(token: first, [Self.enDe: .noAnswer]))
        let second = try #require(Self.waitToken(again))
        #expect(again == [.waitForSystemPairs([Self.enDe], token: second, after: .seconds(5))], "the failure written again")

        let expected: Rule.Effect = switch answer {
        case .installed: .askEngine(.languageReady(.english))
        case .supported: .banner(Self.enDeNeedsDownload)
        case .unsupported, .noAnswer: .banner(Self.enDeUnsupported)
        }
        #expect(rule.handle(.systemPairsAnswered(token: second, [Self.enDe: answer])) == [expected])
        #expect(rule.needsDownloadPair == (answer == .supported ? Self.enDe : nil))
        rule.handle(.resignedActive)
        #expect(rule.handle(.foregrounded) == [], "asked again after its answer")
    }

    @Test("Retry after no answer is seen to run and asks afresh; the second failure is held for its time")
    func retryAfterNoAnswer() throws {
        var rule = Rule()
        let token = try Self.showTimedOut(&rule)
        let retried = rule.handle(.retry)
        let run = try #require(Self.runToken(retried))
        #expect(retried == [.banner(.translating(0)), .startRetryRun(token: run), .cancelSystemWait, .askEngine(.retry)])
        #expect(rule.handle(.systemPairsAnswered(token: token, [Self.enDe: .supported])) == [], "an answer to the old question")

        // The newest-only stream may skip the relaunch: the same state still counts.
        let check = try #require(Self.checkToken(rule.handle(Self.state(Self.needsEnDe))))
        let held = rule.handle(.systemPairChecked(token: check, .noAnswer))
        #expect(held.count == 1 && Self.waitToken(held) != nil, "\(held)")
        #expect(rule.handle(.retryRunElapsed(token: run)) == [.banner(Self.shownTimedOut)])
        rule.handle(.retry)
        #expect(rule.handle(Self.state(.translating(20), more: true)) == [.banner(.translating(20)), .recovered])
    }

    @Test("the question after no answer ends with the engine moving on, a reset or the close; it holds while not active",
          arguments: [Rule.Event.engineState(.translating(0), moreTranslations: false, awaitingReset: false), .reset, .closed])
    func unansweredForgotten(event: TranslationBannerRule.Event) throws {
        var rule = Rule()
        _ = try Self.showTimedOut(&rule)
        #expect(rule.handle(.resignedActive) == [.cancelSystemWait])
        let back = rule.handle(.foregrounded)
        let token = try #require(Self.waitToken(back))
        #expect(back == [.waitForSystemPairs([Self.enDe], token: token, after: .zero)])

        #expect(rule.handle(event).contains(.cancelSystemWait))
        rule.handle(.opened)
        #expect(rule.handle(.systemPairsAnswered(token: token, [Self.enDe: .supported])) == [])
        rule.handle(.resignedActive)
        #expect(rule.handle(.foregrounded) == [])
    }

    @Test("an unanswered pair is asked about beside a paragraph's waited for, whose wait outlives it")
    func unansweredBesideAWait() throws {
        var rule = Rule()
        rule.handle(.systemDownloadFinished(Self.ruDe, .supported))
        let check = try #require(Self.checkToken(rule.handle(Self.state(Self.needsEnDe))))
        let effects = rule.handle(.systemPairChecked(token: check, .noAnswer))
        let token = try #require(Self.waitToken(effects))
        #expect(effects == [.banner(Self.shownTimedOut), .cancelSystemWait,
                            .waitForSystemPairs([Self.ruDe, Self.enDe], token: token, after: .seconds(5))])
        #expect(rule.handle(Self.state(.translating(0))) == [.banner(.translating(0))], "the paragraph's wait ended")
        let next = rule.handle(.systemPairsAnswered(token: token, [Self.ruDe: .supported, Self.enDe: .supported]))
        #expect(next == [.waitForSystemPairs([Self.ruDe], token: try #require(Self.waitToken(next)), after: .seconds(5))])
    }

    /// R-B: a system that was silent while the app was away is no failure to show.
    @Test("no answer while the app is away is not shown; the first after the return is asked again, the next is shown")
    func noAnswerAway() throws {
        var rule = Rule()
        rule.handle(.backgrounded)
        let away = try #require(Self.checkToken(rule.handle(Self.state(Self.needsEnDe))))
        #expect(rule.handle(.systemPairChecked(token: away, .noAnswer)) == [.banner(.none)])
        #expect(rule.failing)
        #expect(rule.handle(.foregrounded) == [.askEngine(.retry)])
        let back = try #require(Self.checkToken(rule.handle(Self.state(Self.needsEnDe))))
        #expect(rule.handle(.systemPairChecked(token: back, .noAnswer)) == [.banner(.none), .askEngine(.retry)])
        _ = try Self.showTimedOut(&rule)
    }

    @Test("a second Download that finds the pair installed ends its wait")
    func secondSheetInstalled() throws {
        var rule = Rule()
        _ = try Self.startWaiting(&rule)
        rule.handle(.systemSheet(open: true))
        rule.handle(.systemSheet(open: false))
        #expect(rule.handle(.systemDownloadFinished(Self.enDe, .installed))
            == [.cancelSystemWait, .askEngine(.languageReady(.english))])
    }

    @Test("no wait survives a language or translator change, or the close", arguments: [Rule.Event.reset, .closed])
    func waitForgotten(event: TranslationBannerRule.Event) throws {
        var rule = Rule()
        let token = try Self.startWaiting(&rule)
        #expect(rule.handle(event).contains(.cancelSystemWait))
        rule.handle(.opened)
        #expect(rule.handle(.systemPairsAnswered(token: token, [Self.enDe: .installed])) == [])
        rule.handle(.resignedActive)
        #expect(rule.handle(.foregrounded) == [])
        // The same pair asked again is the plain card, not the waiting one.
        rule.handle(Self.state(.idle))
        try Self.showNeedsDownload(&rule)
    }

    @Test("the pairs waited for at a close, handed back after the next open: asked at once, the card says waiting, and the wait goes on")
    func waitHandedBack() throws {
        var rule = Rule()
        _ = try Self.startWaiting(&rule)
        #expect(rule.waitingPairs == [Self.enDe])
        rule.handle(.closed)
        #expect(rule.waitingPairs.isEmpty)
        #expect(rule.handle(.systemPairsKept([Self.enDe])) == [], "asked while closed")
        rule.handle(.opened)
        #expect(rule.handle(.systemPairsKept([])) == [])

        let back = rule.handle(.systemPairsKept([Self.enDe, Self.ruDe, Self.enDe]))
        let token = try #require(Self.waitToken(back))
        #expect(back == [.waitForSystemPairs([Self.enDe, Self.ruDe], token: token, after: .zero)])
        let check = try #require(Self.checkToken(rule.handle(Self.state(Self.needsEnDe))))
        #expect(rule.handle(.systemPairChecked(token: check, .supported)) == [.banner(Self.enDeWaiting)])
        let next = rule.handle(.systemPairsAnswered(token: token, [Self.enDe: .supported, Self.ruDe: .installed]))
        #expect(next == [.askEngine(.languageReady(.russian)),
                         .waitForSystemPairs([Self.enDe], token: try #require(Self.waitToken(next)), after: .seconds(5))])
    }

    @Test("pairs handed back while the app is not active or a sheet is open are asked about after it")
    func waitHandedBackAway() throws {
        var away = Rule()
        away.handle(.resignedActive)
        #expect(away.handle(.systemPairsKept([Self.enDe])) == [])
        #expect(Self.waitToken(away.handle(.foregrounded)) != nil)

        var sheet = Rule()
        sheet.handle(.systemSheet(open: true))
        #expect(sheet.handle(.systemPairsKept([Self.enDe])) == [])
        #expect(Self.waitToken(sheet.handle(.systemSheet(open: false))) != nil)
    }

    // MARK: - R-L A Retry is seen to run

    private static func runToken(_ effects: [Rule.Effect]) -> Int? {
        for case let .startRetryRun(token) in effects { return token }
        return nil
    }

    @Test("a Retry that fails at once shows work first, then the answer")
    func retryIsSeen() throws {
        var rule = Rule()
        rule.handle(Self.state(Self.transient))
        let effects = rule.handle(.retry)
        let token = try #require(Self.runToken(effects))
        #expect(effects == [.banner(.translating(0)), .startRetryRun(token: token), .askEngine(.retry)])
        // The newest-only stream may skip the relaunch: the failure is the next state seen.
        #expect(rule.handle(Self.state(Self.transient)) == [], "the answer hid the work")
        #expect(rule.banner == .translating(0))
        #expect(rule.handle(.retryRunElapsed(token: token)) == [.banner(Self.shownTransient)])
        #expect(rule.handle(.retryRunElapsed(token: token)) == [])
    }

    @Test("a Retry that works shows its progress at once; a failure after the run's time shows at once")
    func retryRunGivesWay() throws {
        var rule = Rule()
        rule.handle(Self.state(Self.transient))
        let token = try #require(Self.runToken(rule.handle(.retry)))
        rule.handle(Self.state(Self.transient))
        #expect(rule.handle(Self.state(.translating(20), more: true)) == [.banner(.translating(20)), .recovered])
        #expect(rule.handle(.retryRunElapsed(token: token)) == [], "a failure work has replaced")
        #expect(rule.handle(Self.state(Self.transient)) == [.banner(Self.shownTransient)])
    }

    @Test("a held failure still counts as failing: a translation beside it is no recovery")
    func heldFailureIsFailing() {
        var rule = Rule()
        rule.handle(Self.state(Self.transient))
        rule.handle(.retry)
        #expect(rule.handle(Self.state(Self.transient, more: true)) == [])
        #expect(rule.failing)
    }

    @Test("Retry on System's unsupported pair is seen too; its answer comes through the check")
    func retryUnsupportedPair() throws {
        var rule = Rule()
        let token = try #require(Self.checkToken(rule.handle(Self.state(Self.needsEnDe))))
        rule.handle(.systemPairChecked(token: token, .unsupported))
        let run = try #require(Self.runToken(rule.handle(.retry)))
        #expect(rule.banner == .translating(0))
        let again = try #require(Self.checkToken(rule.handle(Self.state(Self.needsEnDe))))
        #expect(rule.handle(.systemPairChecked(token: again, .unsupported)) == [])
        #expect(rule.handle(.retryRunElapsed(token: run)) == [.banner(Self.enDeUnsupported)])
        #expect(Self.runToken(rule.handle(.retry)) != nil, "only the first Retry was seen")
    }

    @Test("no retry run survives a reset or the close; its held failure is forgotten", arguments: [Rule.Event.reset, .closed])
    func retryRunForgotten(event: TranslationBannerRule.Event) throws {
        var rule = Rule()
        rule.handle(Self.state(Self.transient))
        let token = try #require(Self.runToken(rule.handle(.retry)))
        rule.handle(Self.state(Self.transient))
        #expect(rule.handle(event).contains(.cancelRetryRun))
        #expect(rule.handle(.retryRunElapsed(token: token)) == [])
        rule.handle(.opened)
        #expect(rule.handle(Self.state(Self.transient)) == [.banner(Self.shownTransient)])
    }

    @Test("the needs-download text names the languages in English")
    func needsDownloadText() {
        #expect(Rule.needsDownloadText(Rule.Pair(.german, .russian))
            == "System translation needs the German and Russian languages — tap Download")
    }
}

import Foundation

/// What the reader shows over the top of its list for its own translation (the progress pill, the
/// failure card or pill, System's needs-download card), or nothing.
public enum TranslationBanner: Equatable, Sendable {
    case none
    /// A pack is being prepared: its percentage, or nil when unknown.
    case preparing(Int?)
    case translating(Int)
    /// `message` for the card (it may name its buttons), `short` for the one-line pill (it names
    /// none), `persistent` when retrying will not help (no or invalid key, an unsupported pair).
    case failed(message: String, short: String, persistent: Bool)
    /// System (Apple)'s languages for a pair are not downloaded: nothing is translated until iOS's
    /// own sheet downloads them. `waiting`: the sheet has closed and they are still missing (a
    /// download that goes on, or one the reader refused: iOS does not say which); translation starts by
    /// itself once they are here.
    case needsDownload(message: String, waiting: Bool = false)

    /// A Retry brings the same answer back: a persistent failure or the needs-download card (R-G).
    /// While one is the banner the reader's bars do not hide by themselves (`ReaderBars`), and a
    /// Retry or a chapter fill keeps it through the relaunch (R-C).
    public var isPersistent: Bool {
        switch self {
        case .failed(_, _, let persistent): persistent
        case .needsDownload: true
        case .none, .preparing, .translating: false
        }
    }

    /// The reader's translation stopped working or waits for its model (R-J): "Preparing
    /// translation…", any failure, the needs-download card.
    public var isFailing: Bool {
        switch self {
        case .preparing, .failed, .needsDownload: true
        case .none, .translating: false
        }
    }
}

/// The reader's banner rule (2026-12-25, rules R-A … R-J): every flag the banner depends on, one
/// event in, the effects the translation model must carry out out. It starts no task, reads no clock
/// and holds no engine: the model runs the 300 ms timer, the System check and the engine calls, and
/// reports their ends as events.
///
/// - The engine's state decides the banner (`stateChanged`): `.idle` none, `.translating` its
///   percentage, a failure its card, `.partial` / `.fallbackNotice` nothing. A state equal to the
///   last one counts only after the engine was asked again or reset (`countsNext`: the newest-only
///   stream may have skipped the states between).
/// - R-A "Preparing translation…": at once for a progress below 1; otherwise only once the
///   `preparingDelay` is over and the engine itself still says `downloadingModel` (the delay watches
///   again while the rule says `downloadingModel`); a banner write ends the delay. A delay whose time
///   is over while the rule's state has left `downloadingModel` for one that writes no banner ended by
///   itself: it is forgotten, and the next wait starts a delay of its own (2026-12-25; before, it
///   counted as running until the next write and blocked that delay). A delay still running when the
///   wait comes back is the only one: it decides.
/// - R-B the background (ruling R7, final form): `backgrounded` sets a flag. While it is set and the
///   app has not returned, a transient failure is neither shown nor retried. The return asks the
///   engine again. After the return the first transient failure is hidden and asked again once,
///   which spends the flag. A new translation, or a shown failure (persistent included), spends it
///   at any time. A return without the flag (from `.inactive`) asks nothing. System's states leave
///   it alone.
/// - R-C a Retry or chapter fill while a persistent banner shows keeps it through the relaunch's
///   `.translating(0)`.
/// - R-D a `.needsDownload` is checked against the system: unsupported is a persistent failure,
///   supported the needs-download card (its pair kept for Download), installed since the engine asked
///   is tried again once — spent until a translation arrives, a reset, a Retry, or iOS's sheet found
///   the pair installed. A check answered after the rule's state moved on, or after a newer check, is
///   dropped. No answer in time says nothing about the pair: unless it is waited for (R-K) it is the
///   transient failure "took too long" (R-B and R-L hold for it), and the system is asked again as in
///   R-K until it answers, the engine moves on or is asked again; the late answer decides as here.
/// - R-F a reset (language, provider, key) forgets the keep, the System retry, the pair and the
///   running check, and makes the next state count; the banner stays until that state. The
///   background flag and a running preparing delay are left as they are.
/// - R-J `failing` (for the word lookup's own retry): set by a failing banner and by a hidden
///   failure; a state with more translations than before, under no failing banner and with no reset
///   awaited, is a recovery (`.recovered`) and clears it.
/// - R-K waiting for System's languages (2026-12-31): iOS's sheet for a pair closed and the pair is
///   still not installed. The card says so (`waiting`) and the system is asked about the pair every
///   `systemWaitInterval`, only while the app is active and no sheet is open (a return asks at once);
///   installed, the engine takes the languages. A paragraph's pair is waited for the same way without
///   touching the banner. The wait ends with the pair installed or unsupported, a reset, the close;
///   the model keeps `waitingPairs` over a close and hands them back once the reader is open again for
///   the same languages and translator (`systemPairsKept`: asked at once). Nothing here downloads.
/// - R-L a Retry is seen to run (2026-12-31): on a transient failure, or on System's unsupported pair,
///   it shows "Translating…" at once, and a failure answered within `retryRun` is held until that time
///   is over (System's needs-download card is held the same way). Work and the empty banner take its
///   place at once. A persistent failure of another kind keeps
///   itself (R-C).
/// - `closed`: the banner is written empty (always), every flag is forgotten, and every event is
///   ignored until `opened`.
///
/// Every banner write is an effect (`.banner`), equal ones included: the reader's listener hears
/// each write.
public struct TranslationBannerRule: Equatable, Sendable {
    /// A System (Apple) language pair.
    public struct Pair: Hashable, Sendable {
        public let source: Language
        public let target: Language

        public init(_ source: Language, _ target: Language) {
            self.source = source
            self.target = target
        }
    }

    /// What the system says about a pair (Data's `SystemPairStatus`).
    public enum SystemAnswer: Equatable, Sendable {
        case installed, supported, unsupported
        /// The system did not answer in time.
        case noAnswer
    }

    /// How the engine is asked again.
    public enum Ask: Equatable, Sendable {
        /// `retry()`: the segment that failed.
        case retry
        /// `languageReady(_:)`: System's languages for a pair with this language are here.
        case languageReady(Language)
    }

    public enum Event: Equatable, Sendable {
        /// The engine's next state; `moreTranslations` when its snapshot holds more translations than
        /// the one before; `awaitingReset` while the engine has not answered the model's last reset.
        case engineState(TranslationState, moreTranslations: Bool, awaitingReset: Bool)
        /// The delay started by `.startPreparingDelay(token)` is over; `engineNow` is the engine's own
        /// current state then.
        case preparingDelayElapsed(token: Int, engineNow: TranslationState?)
        /// The app went to the background.
        case backgrounded
        /// The app is active again (from the background or from `.inactive`).
        case foregrounded
        /// The app stopped being active (also on the way to the background).
        case resignedActive
        /// The banner's Retry.
        case retry
        /// "Translate the rest of this chapter" was sent to the engine.
        case fillChapter
        /// A language, provider or key change was sent to the engine (it discards its translations).
        case reset
        /// The answer of the check started by `.checkSystemPair(_, token)`.
        case systemPairChecked(token: Int, SystemAnswer)
        /// iOS's download sheet was asked for (`true`), or none is any more.
        case systemSheet(open: Bool)
        /// iOS's download sheet for a pair closed, and the system's answer for it then.
        case systemDownloadFinished(Pair, SystemAnswer)
        /// The pairs waited for when the reader's translation closed: it is open again, for the same
        /// languages and translator.
        case systemPairsKept([Pair])
        /// The answers to `.waitForSystemPairs(_, token, _)`.
        case systemPairsAnswered(token: Int, [Pair: SystemAnswer])
        /// The time of `.startRetryRun(token)` is over.
        case retryRunElapsed(token: Int)
        /// The reader closed its translation.
        case closed
        /// The translation is opened again after a close.
        case opened
    }

    public enum Effect: Equatable, Sendable {
        /// Write the banner (equal or not).
        case banner(TranslationBanner)
        /// Ask the engine again; its next state counts even if it equals the last one.
        case askEngine(Ask)
        /// Start (or start again) the `preparingDelay`, then report `.preparingDelayElapsed(token)`.
        case startPreparingDelay(token: Int)
        case cancelPreparingDelay
        /// Ask the system about the pair (replacing a check still running), then report
        /// `.systemPairChecked(token)`.
        case checkSystemPair(Pair, token: Int)
        case cancelSystemCheck
        /// After the delay ask the system about each pair, then report `.systemPairsAnswered(token)`.
        case waitForSystemPairs([Pair], token: Int, after: Duration)
        case cancelSystemWait
        /// Start `retryRun`, then report `.retryRunElapsed(token)`.
        case startRetryRun(token: Int)
        case cancelRetryRun
        /// A failed word lookup of the reader's pair may be asked again (after the snapshot is
        /// published).
        case recovered
    }

    /// How long a `downloadingModel` state without a progress below 1 must last before the banner
    /// says "Preparing translation…" (an installed pack passes through it on every segment).
    public static let preparingDelay = Duration.milliseconds(300)
    /// How long a Retry shows as work before a failure may take its place.
    public static let retryRun = Duration.milliseconds(800)
    /// How often the system is asked about the pairs waited for.
    public static let systemWaitInterval = Duration.seconds(5)

    public private(set) var banner: TranslationBanner = .none
    /// The reader's translation stopped working or waited for its model since it last translated
    /// (R-J).
    public private(set) var failing = false
    /// The needs-download card's pair (the state's pair, which need not be the book's).
    public private(set) var needsDownloadPair: Pair?

    /// The last engine state received.
    private var lastState: TranslationState = .idle
    /// The engine was asked again or reset: its next state counts even when equal to the last.
    private var countsNext = false
    /// R-B: set by the background; spent as the type's notes say.
    private var cutByBackground = false
    /// R-B: the app came back since `cutByBackground` was set.
    private var returnedSinceCut = false
    /// R-C: a Retry or fill asked while a persistent banner showed.
    private var keepThroughRelaunch = false
    /// R-D: an installed pair was tried again once.
    private var systemRetrySpent = false
    /// R-A: the running delay's token (kept until the next banner write, or its end on a silent state).
    private var preparingDelayToken: Int?
    /// R-D: the running check, and the state it was asked for.
    private var systemCheck: SystemCheck?
    /// R-K: the pairs waited for, in the order asked; the running wait's token; what holds the wait.
    public private(set) var waitingPairs: [Pair] = []
    private var waitToken: Int?
    /// R-D: the pair of the shown "took too long", asked about again beside the pairs waited for.
    private var unansweredPair: Pair?
    private var sheetOpen = false
    private var inactive = false
    /// R-L: the running retry's token, and the failure held until its time is over.
    private var retryRunToken: Int?
    private var heldFailure: TranslationBanner?
    /// The last "doesn't support" of a System check: while it is the banner, its Retry is seen to run.
    private var unsupportedPairFailure: TranslationBanner?
    private var nextToken = 0
    private var closed = false

    public init() {}

    private struct SystemCheck: Equatable, Sendable {
        let token: Int
        let pair: Pair
        let asked: TranslationState
    }

    /// One event: the rule's new state, and what the model must do, in order.
    @discardableResult
    public mutating func handle(_ event: Event) -> [Effect] {
        if closed {
            if case .opened = event { closed = false }
            return []
        }
        var effects: [Effect] = []
        switch event {
        case let .engineState(state, more, awaitingReset):
            engineState(state, moreTranslations: more, awaitingReset: awaitingReset, &effects)
        case let .preparingDelayElapsed(token, engineNow):
            preparingDelayElapsed(token, engineNow, &effects)
        case .backgrounded:
            cutByBackground = true
            returnedSinceCut = false
            inactive = true
            pauseWait(&effects)
        case .resignedActive:
            inactive = true
            pauseWait(&effects)
        case .foregrounded:
            if cutByBackground, !returnedSinceCut {
                returnedSinceCut = true
                // The waiting card must not blink at every return.
                if case .needsDownload(_, waiting: true) = banner { keepThroughRelaunch = true }
                ask(.retry, &effects)
            }
            if inactive {
                inactive = false
                resumeWait(after: .zero, &effects)
            }
        case .retry:
            systemRetrySpent = false
            if case .failed(_, _, let persistent) = banner, !persistent || banner == unsupportedPairFailure {
                keepThroughRelaunch = false
                write(.translating(0), &effects)
                let token = takeToken()
                retryRunToken = token
                effects.append(.startRetryRun(token: token))
            } else {
                keepThroughRelaunch = banner.isPersistent
            }
            ask(.retry, &effects)
        case .fillChapter:
            keepThroughRelaunch = banner.isPersistent
        case .reset:
            keepThroughRelaunch = false
            systemRetrySpent = false
            needsDownloadPair = nil
            if systemCheck != nil {
                systemCheck = nil
                effects.append(.cancelSystemCheck)
            }
            waitingPairs = []
            unansweredPair = nil
            sheetOpen = false
            pauseWait(&effects)
            heldFailure = nil
            if retryRunToken != nil {
                retryRunToken = nil
                effects.append(.cancelRetryRun)
            }
            // The first state after the reset can equal the last one seen (the engine got there
            // before the model followed it again): it must still be handled, or a needs-download
            // card would keep showing with no pair for its Download.
            countsNext = true
        case let .systemPairChecked(token, answer):
            systemPairChecked(token, answer, &effects)
        case let .systemSheet(open):
            sheetOpen = open
            pauseWait(&effects)
            if !open { resumeWait(after: Self.systemWaitInterval, &effects) }
        case let .systemDownloadFinished(pair, answer):
            if answer == .supported || answer == .noAnswer {
                if !waitingPairs.contains(pair) { waitingPairs.append(pair) }
                if case .needsDownload = banner, needsDownloadPair == pair { showNeedsDownload(pair, &effects) }
            }
            pauseWait(&effects)
            answered(pair, answer, &effects)
            resumeWait(after: Self.systemWaitInterval, &effects)
        case let .systemPairsKept(pairs):
            for pair in pairs where !waitingPairs.contains(pair) { waitingPairs.append(pair) }
            pauseWait(&effects)
            resumeWait(after: .zero, &effects)
        case let .systemPairsAnswered(token, answers):
            guard token == waitToken else { break }
            waitToken = nil
            for pair in waitingPairs {
                if let answer = answers[pair] { answered(pair, answer, &effects) }
            }
            if let pair = unansweredPair, let answer = answers[pair] { answeredLate(pair, answer, &effects) }
            resumeWait(after: Self.systemWaitInterval, &effects)
        case let .retryRunElapsed(token):
            guard token == retryRunToken else { break }
            retryRunToken = nil
            if let held = heldFailure {
                heldFailure = nil
                write(held, &effects)
            }
        case .closed:
            if preparingDelayToken != nil { effects.append(.cancelPreparingDelay) }
            if systemCheck != nil { effects.append(.cancelSystemCheck) }
            pauseWait(&effects)
            if retryRunToken != nil { effects.append(.cancelRetryRun) }
            // Tokens go on counting: an end reported for a delay or check from before the close never
            // matches one started after the next open.
            let tokens = nextToken
            self = Self()
            nextToken = tokens
            closed = true
            effects.append(.banner(.none))
        case .opened:
            break
        }
        return effects
    }

    private mutating func engineState(
        _ state: TranslationState, moreTranslations: Bool, awaitingReset: Bool, _ effects: inout [Effect]
    ) {
        let before = lastState
        lastState = state
        // First: a state that both adds a translation and carries a transient failure shows it.
        if cutByBackground || systemRetrySpent, moreTranslations {
            cutByBackground = false
            systemRetrySpent = false
        }
        if state != before || countsNext {
            countsNext = false
            stateChanged(state, &effects)
        }
        // A failing banner still showing keeps (or makes) the reader failing, so a translation that
        // arrives under it — a cached segment, a paragraph in another language — does not spend the
        // recovery; no recovery while a reset is awaited (the translations may be the old language's).
        if (heldFailure ?? banner).isFailing {
            failing = true
        } else if failing, !awaitingReset, moreTranslations {
            failing = false
            effects.append(.recovered)
        }
    }

    private mutating func stateChanged(_ state: TranslationState, _ effects: inout [Effect]) {
        // A relaunch asked for while a persistent banner showed: the same answer is on its way.
        if keepThroughRelaunch, state == .translating(0) { return }
        forgetUnanswered(&effects)
        keepThroughRelaunch = false
        switch state {
        case .idle:
            write(.none, &effects)
        case .translating(let progress):
            write(.translating(progress), &effects)
        // The engine publishes a fetch as `downloadingModel`; `fetchingModel` is read the same way.
        case .downloadingModel(let progress), .fetchingModel(let progress):
            if let progress, progress.isFinite, progress < 1 {
                write(.preparing(Int(max(progress, 0) * 100)), &effects)
            } else if preparingDelayToken == nil {
                // An installed pack passes through here on every segment: shown only if it lasts.
                let token = takeToken()
                preparingDelayToken = token
                effects.append(.startPreparingDelay(token: token))
            }
        case let .error(message, persistent, short):
            if !persistent, hiddenByBackground(&effects) { return }
            cutByBackground = false
            write(.failed(message: message, short: short, persistent: persistent), &effects)
        case let .needsDownload(source, target, _):
            // The state's pair (a paragraph's, possibly not the book's). The background flag is left
            // alone: no cut download to account for.
            let token = takeToken()
            let pair = Pair(source, target)
            systemCheck = SystemCheck(token: token, pair: pair, asked: state)
            effects.append(.checkSystemPair(pair, token: token))
        case .partial, .fallbackNotice:
            break
        }
    }

    /// R-B: whether a transient failure is hidden, and what follows it.
    private mutating func hiddenByBackground(_ effects: inout [Effect]) -> Bool {
        guard cutByBackground else { return false }
        // Most likely the system's own cut of a download in the background: not shown.
        write(.none, &effects)
        failing = true
        if returnedSinceCut {
            // Back already: asked again once, then the flag is spent.
            cutByBackground = false
            ask(.retry, &effects)
        }
        // Still away: the return asks again.
        return true
    }

    private mutating func preparingDelayElapsed(_ token: Int, _ engineNow: TranslationState?, _ effects: inout [Effect]) {
        guard token == preparingDelayToken else { return }
        guard case .downloadingModel = lastState else {
            // Ended by itself: the rule's state left the wait for one that writes no banner (a state
            // that writes one has ended the delay already). The timer is over; the next wait has its own.
            preparingDelayToken = nil
            return
        }
        if case .downloadingModel = engineNow {
            write(.preparing(nil), &effects)
        } else {
            // The engine has moved on, but a later value equal to the rule's state (the engine back in
            // `downloadingModel`, the states between skipped) would start no delay: watch again.
            effects.append(.startPreparingDelay(token: token))
        }
    }

    private mutating func systemPairChecked(_ token: Int, _ answer: SystemAnswer, _ effects: inout [Effect]) {
        guard let check = systemCheck, check.token == token else { return }
        systemCheck = nil
        guard lastState == check.asked else { return }
        switch answer {
        case .noAnswer where waitingPairs.contains(check.pair):
            showNeedsDownload(check.pair, &effects)
        case .noAnswer:
            showTimedOut(check.pair, &effects)
        case .unsupported:
            showSystemUnsupported(check.pair, &effects)
        case .supported:
            showNeedsDownload(check.pair, &effects)
        case .installed where !systemRetrySpent:
            // Downloaded since the engine asked: tried again once.
            systemRetrySpent = true
            ask(.languageReady(check.pair.source), &effects)
        case .installed:
            // Said installed again, and the engine still finds them missing: no loop.
            showNeedsDownload(check.pair, &effects)
        }
    }

    private mutating func showNeedsDownload(_ pair: Pair, _ effects: inout [Effect]) {
        needsDownloadPair = pair
        let waiting = waitingPairs.contains(pair)
        write(.needsDownload(message: waiting ? Self.waitingText(pair) : Self.needsDownloadText(pair), waiting: waiting), &effects)
    }

    /// The system's answer for a pair whose sheet has closed or that is waited for (R-K).
    private mutating func answered(_ pair: Pair, _ answer: SystemAnswer, _ effects: inout [Effect]) {
        switch answer {
        case .installed:
            waitingPairs.removeAll { $0 == pair }
            systemRetrySpent = false
            ask(.languageReady(pair.source), &effects)
        case .unsupported:
            waitingPairs.removeAll { $0 == pair }
            if needsDownloadPair == pair { showSystemUnsupported(pair, &effects) }
        case .supported, .noAnswer:
            break
        }
    }

    /// The system was silent about the pair: neither "doesn't support" nor a download to offer.
    private mutating func showTimedOut(_ pair: Pair, _ effects: inout [Effect]) {
        needsDownloadPair = nil
        if hiddenByBackground(&effects) { return }
        let error = SystemTranslationUnavailableError(.timedOut)
        write(.failed(message: error.description, short: error.short, persistent: error.isPersistent), &effects)
        unansweredPair = pair
        pauseWait(&effects)
        resumeWait(after: Self.systemWaitInterval, &effects)
    }

    /// The system's answer about `unansweredPair`.
    private mutating func answeredLate(_ pair: Pair, _ answer: SystemAnswer, _ effects: inout [Effect]) {
        switch answer {
        case .noAnswer: return
        case .installed: ask(.languageReady(pair.source), &effects)
        case .supported: showNeedsDownload(pair, &effects)
        case .unsupported: showSystemUnsupported(pair, &effects)
        }
        unansweredPair = nil
    }

    /// The failure is no longer what the engine says: nothing more is asked for it.
    private mutating func forgetUnanswered(_ effects: inout [Effect]) {
        guard unansweredPair != nil else { return }
        unansweredPair = nil
        if waitingPairs.isEmpty { pauseWait(&effects) }
    }

    /// Asks about the pairs waited for (and the unanswered one) after `delay`, unless there are none or
    /// the wait is held.
    private mutating func resumeWait(after delay: Duration, _ effects: inout [Effect]) {
        var pairs = waitingPairs
        if let pair = unansweredPair, !pairs.contains(pair) { pairs.append(pair) }
        guard waitToken == nil, !pairs.isEmpty, !sheetOpen, !inactive else { return }
        let token = takeToken()
        waitToken = token
        effects.append(.waitForSystemPairs(pairs, token: token, after: delay))
    }

    private mutating func pauseWait(_ effects: inout [Effect]) {
        guard waitToken != nil else { return }
        waitToken = nil
        effects.append(.cancelSystemWait)
    }

    /// Listed by the system, but not a pair this device translates: its sheet could never succeed.
    private mutating func showSystemUnsupported(_ pair: Pair, _ effects: inout [Effect]) {
        needsDownloadPair = nil
        let error = SystemTranslationUnavailableError(.pairUnsupported(pair.source, pair.target))
        let failure = TranslationBanner.failed(message: error.description, short: error.short, persistent: true)
        unsupportedPairFailure = failure
        write(failure, &effects)
    }

    private mutating func ask(_ ask: Ask, _ effects: inout [Effect]) {
        // The languages are here: what comes next is a new answer, not the kept one's relaunch.
        if case .languageReady = ask { keepThroughRelaunch = false }
        countsNext = true
        forgetUnanswered(&effects)
        effects.append(.askEngine(ask))
    }

    /// The one banner write: ends a running preparing delay, makes a failing banner's reader failing.
    /// While a Retry is being shown (R-L) a failure is held, and anything else forgets a held one.
    private mutating func write(_ value: TranslationBanner, _ effects: inout [Effect]) {
        if preparingDelayToken != nil {
            preparingDelayToken = nil
            effects.append(.cancelPreparingDelay)
        }
        if value.isFailing { failing = true }
        heldFailure = nil
        if retryRunToken != nil {
            switch value {
            case .failed, .needsDownload:
                heldFailure = value
                return
            case .none, .preparing, .translating: break
            }
        }
        banner = value
        effects.append(.banner(value))
    }

    private mutating func takeToken() -> Int {
        nextToken += 1
        return nextToken
    }

    /// The languages by their English names, as the untranslated banner names them ("German", not
    /// the endonym `displayName`).
    public static func needsDownloadText(_ pair: Pair) -> String {
        "System translation needs the \(LanguageName.english(pair.source.code)) and "
            + "\(LanguageName.english(pair.target.code)) languages — tap Download"
    }

    /// The waiting card's text: true both when iOS still downloads and when the reader refused.
    public static func waitingText(_ pair: Pair) -> String {
        "The \(LanguageName.english(pair.source.code)) and \(LanguageName.english(pair.target.code)) languages "
            + "aren't downloaded yet. If iOS is downloading them, translation starts by itself when they are "
            + "ready; if not, tap Download."
    }
}

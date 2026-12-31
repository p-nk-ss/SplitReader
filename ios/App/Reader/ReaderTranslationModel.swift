import Foundation
import MirrolitCore
import MirrolitData
import Observation

/// The reader's translation for one book (the translation part of `ReaderViewModel.kt`; notes §5.3):
/// detects the book's language, keeps the reader's source and target choices, drives the reader's
/// `ReaderTranslationEngine` from what is on screen, runs "Download and translate", and reduces the
/// engine's state to a banner and the list's `TranslationSnapshot`.
///
/// - Engine calls go out in the order they were made (one queue, one consumer): a viewport sent after
///   an `open` never reaches the engine before it.
/// - `snapshot.shown` is `appearance.showTranslation && translatable`; its `splitRatio` follows the
///   appearance. The engine's chapter arrays are passed on as they are, so an unchanged chapter keeps
///   its storage from one snapshot to the next (the list's diff skips it).
/// - The banner (`Banner`) and every flag it depends on are one value, `rule` (Core's
///   `TranslationBannerRule`, whose notes state the rules: "Preparing translation…" after 300 ms
///   ("Differs" 3), the trip to the background ("Differs" 5, ruling R7, final form), the relaunch
///   keep, System's check, the reset, the word lookup's recovery). The model feeds it the engine's
///   states and the reader's events and carries out its effects: the 300 ms timer (on the injected
///   clock), a Retry's shortest time on the same clock, System's live check, the wait for its languages
///   (R-K: the system asked again every 5 s), and asking the engine again (`askEngineAgain`). Every banner write
///   is the rule's (`carryOut`), the close's included.
/// - A "Download and translate" the system cut (`BackgroundWorkCutError`) is started again as Core's
///   `CutDownloadRule` decides (keyed by language): cut while the app is in the background — asked of
///   the reader's one `AppActivity` at the cut — it waits for the return (every return); cut while
///   not, it starts again at most once per tap, then fails. Its button says "Downloading…" while it
///   waits.
/// - After `close` nothing of the engine is read any more and no download runs.
///
/// Open and close (a tab switch under the reader closes it; the return opens the same model
/// again): every open has its own engine (`composition.makeEngine()`, with its use case and the
/// selection translator over it) and its own call queue; `close` shuts that engine down and ends its
/// queue, and nothing is ever sent to it again. `bookLoaded` on a closed model opens it again
/// (`isClosed` is true between the two). While it reopens (from that call until its engine opens)
/// it behaves as during its first open, with the book it already has:
/// - kept: a word selection, a paragraph's "Download and translate", a source or target choice, a
///   translator choice (through the settings), the list's visible range and a jump — the new engine
///   starts at the model's own `position` with its last visible range, which it keeps across the
///   close (the first open starts at the position `bookLoaded` is given);
/// - no-ops: a chapter fill (no engine open yet), System's banner Download (no card shows); Retry
///   (no banner shows) reaches the new engine before its open and changes nothing.
/// The snapshot shown when it closed stays on screen until the new engine's open hides it (an open
/// is a reset), when the source, target and translator are those of the close; otherwise it goes at
/// once (the source and target are read again from the preferences when the reopen begins; another
/// translator, when the settings' first value arrives, resets as any provider change does). Kept
/// rows (`kept`, 2026-12-25): the rows that showed a final state at the close — a translated text
/// (with its translated-from note, if any) or a row shown as it is (an `original` note, or a
/// `needsModel` note with its download button) — are taken from the snapshot of that close and, after
/// the open hid the rest, keep showing while the new engine has nothing for them (no text, no note).
/// A row goes for good once the engine, its reset answered, reports a text or a note for it; every
/// row goes at a failure from the engine (`.error`, `.needsDownload`), at any other reset (a source,
/// target, translator or key change, the reopen's changed pair), and at a close, which takes the rows
/// of its own snapshot for the next return. Rows that showed the placeholder show it as before. A
/// kept download button downloads for the engine its note names (`noteProvider` reads kept notes
/// too), as the real one does. The banner, the rule's "more translations" and the fallback strip
/// follow the engine alone. The banner rule starts again fresh (`.opened`); a download cancelled at the
/// close is not resumed by itself (its `.part` resumes on the next tap); the background is the
/// caller's to tell the banner rule again (a reopen begins with the rule fresh). Until the settings' first
/// value of the reopen arrives (a few main-actor hops) the translator is the one of the close: a
/// word, a download or a source choice in that window goes to it once, then a changed translator
/// clears and resets as any provider change does. A word selected while reopening keeps its lookup
/// when the engine opens: the paragraph's note at the close is kept with the row
/// (`closeStaleSelection` closes it only when the engine reports another lookup).
///
/// The translator (Plan 2C; reader notes §6.3 item 5, core notes §13): `provider` follows the
/// settings' `configUpdates()` (Offline HQ until the first value; a book opens only once that value
/// is here). A changed `current` reaches the engine through `settingsChanged`, which discards the old
/// provider's translations; until the engine has answered that reset nothing of them is shown (the
/// snapshot's translations and the fallback notice alike). `configureProvider` stores the key first
/// (`saveKey`, which also selects); only then is the engine re-planned — through the provider change
/// when the provider changed, else through `invalidate` (never a re-plan with the old provider).
/// `clearProvider` re-plans only when it cleared the provider in use. The model never keeps a key:
/// it passes it straight to the settings.
///
/// System (Apple): a `.needsDownload` from the engine is checked against the system's live status
/// (`composition.systemStatus`, the model's one door to it); the rule decides what the answer shows.
/// Its languages are never downloaded here: the banner's Download and a paragraph's "Download and
/// translate" for a System note raise `systemDownloadRequest`, which the view turns into iOS's own
/// sheet (`systemLanguageDownload`); `systemDownloadFinished` checks again. Still missing then, the pair
/// is waited for: the banner (or the paragraph's button, `.waiting`) says so, and the system is asked
/// about it until it is installed, by the banner rule's R-K; nothing downloads without a tap. A close
/// ends the questions but keeps the pairs (`keptWait`): the next open with the same source, target and
/// translator hands them back to the rule, which asks at once; any other reset forgets them.
@MainActor
@Observable
final class ReaderTranslationModel {
    typealias Banner = TranslationBanner

    /// Whether the on-device engine has what it needs for the reader's pair (asked by `checkModel`):
    /// Offline HQ's pack, System's languages.
    enum ModelStatus: Equatable {
        case unknown, downloaded, notDownloaded

        /// The picker's status line for `provider`, the translator that answers; nil makes no claim
        /// (not asked, or an online engine, which has nothing to download). After a fallback
        /// (`fallbackFrom`: the translator chosen, which does not answer) the line always shows: the
        /// one answering, its state when known, and "FALLBACK FROM <chosen>" — "OFFLINE HQ ·
        /// DOWNLOADED · FALLBACK FROM SYSTEM".
        func label(_ provider: TranslationProvider, fallbackFrom: TranslationProvider? = nil) -> String? {
            let state: String? = switch self {
            case .unknown: nil
            case .downloaded: "DOWNLOADED"
            case .notDownloaded: "NOT DOWNLOADED"
            }
            if let fallbackFrom {
                let note = "FALLBACK FROM \(Self.name(fallbackFrom))"
                return ([Self.name(provider)] + (provider.requiresNetwork ? [] : [state].compactMap { $0 }) + [note])
                    .joined(separator: " · ")
            }
            guard !provider.requiresNetwork, let state else { return nil }
            return "\(Self.name(provider)) · \(state)"
        }

        /// A translator's name in the status line.
        static func name(_ provider: TranslationProvider) -> String {
            switch provider {
            case .bergamot: "OFFLINE HQ"
            case .system: "SYSTEM"
            case .quickTranslate: "QUICK TRANSLATE"
            case .googleCloud: "GOOGLE CLOUD"
            case .deepl: "DEEPL"
            case .azure: "AZURE"
            }
        }
    }

    /// Another translator answers than the one chosen (the engine's fallback notice): who was chosen,
    /// who answers.
    struct Fallback: Equatable {
        let requested: TranslationProvider
        let servedBy: TranslationProvider
    }

    /// What the book's text was detected as (recomputed on every open; never stored).
    private(set) var detection: SourceDetection = .unknown
    /// The reader's choice of the book's language (stored per book), nil for "Automatic".
    private(set) var chosenSource: Language?
    /// The language translated from: the choice, else the detected one when supported.
    private(set) var source: Language?
    private(set) var target: Language
    private(set) var snapshot: TranslationSnapshot = .off
    /// The rule's banner, written only by `carryOut` (every write, equal ones included, reaches
    /// `onBannerChange`).
    private(set) var banner: Banner = .none {
        didSet { onBannerChange?(oldValue, banner) }
    }
    /// The state of `answering`'s model (Offline HQ's pack, System's languages) for the pair, as
    /// `checkModel` last found it.
    private(set) var modelStatus: ModelStatus = .unknown
    /// The translator in use: the settings' `current`, Offline HQ until their first value.
    private(set) var provider = TranslationProvider.bergamot
    /// The settings' last value (the picker's rows), nil until the first.
    private(set) var config: TranslatorConfigState?
    /// The fallback strip's text when another engine translates than the one chosen (it names who
    /// really answered); nil when none. Lives until the engine's next discard.
    private(set) var notice: String?
    /// The fallback behind `notice`, while it lives.
    private(set) var fallback: Fallback?
    /// The translator that answers: the fallback's engine while one serves, else `provider`. The
    /// language picker's privacy and status lines name it; the translator picker keeps `provider`
    /// selected.
    var answering: TranslationProvider { fallback?.servedBy ?? provider }
    /// iOS's download sheet asked for System's languages (the needs-download banner's Download, a
    /// paragraph's "Download and translate" for a System note). The view's `systemLanguageDownload`
    /// shows the sheet and sets it back to nil when the sheet is done.
    var systemDownloadRequest: SystemDownloadRequest? {
        didSet {
            onSystemDownloadRequestChange?(oldValue, systemDownloadRequest)
            // Nothing of the reader changes under iOS's sheet: the wait for languages holds meanwhile.
            if (oldValue == nil) != (systemDownloadRequest == nil) {
                carryOut(rule.handle(.systemSheet(open: systemDownloadRequest != nil)))
            }
        }
    }
    /// The reader's word selection and its translation, nil when there is none: the selection
    /// translator's state (`ReaderTranslationModel+Selection.swift`). Dropped at every clearing event
    /// listed there.
    private(set) var selection: WordSelection? {
        didSet { onSelectionChange?(oldValue, selection) }
    }
    /// `appearance.showTranslation`, as last sent to the engine.
    private var paneVisible: Bool

    /// False for a book in a language the translators lack (or none detected) until the reader picks one.
    var translatable: Bool {
        if chosenSource != nil { return true }
        if case .supported = detection { return true }
        return false
    }

    /// "Translate the rest of this chapter": for a key provider (Kotlin: `category == ADVANCED`) with
    /// the translation shown.
    var canFillChapter: Bool { provider.requiresApiKey && snapshot.shown }

    /// System (Apple) lists the reader's pair (`systemProvider.supports`, from the languages its last
    /// refresh read): the only thing that lists the System row in the reader's picker. False while
    /// the book is untranslatable (no `source` then).
    var systemSupportsPair: Bool {
        guard let source else { return false }
        return composition.systemProvider.supports(source, target)
    }

    @ObservationIgnored let uri: String
    @ObservationIgnored private let composition: TranslationComposition
    /// The translator settings, asked of the composition once.
    @ObservationIgnored private let settings: Task<any TranslatorSettings, Never>
    @ObservationIgnored private var configFollower: Task<Void, Never>?
    /// `bookLoaded` waiting for the settings' first value.
    @ObservationIgnored private var configWaiters: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored private let preferences: any ReadingPreferences
    @ObservationIgnored private let appearance: LiveAppearance
    @ObservationIgnored private let clock: any Clock<Duration>
    /// This open's engine, its use case and its call queue (new at every open; the closed one's
    /// queue has ended).
    @ObservationIgnored private var engine: ReaderTranslationEngine
    @ObservationIgnored private var useCase: TranslateTextUseCase
    @ObservationIgnored private var calls: AsyncStream<@Sendable (ReaderTranslationEngine) async -> Void>.Continuation
    @ObservationIgnored private var callsConsumer: Task<Void, Never>?
    /// Translates the selection through the engine's own use case (one request per long press and
    /// per handle release); its state is mirrored into `selection`. Used only by the selection
    /// extension. New with every open's use case.
    @ObservationIgnored private(set) var selectionTranslator: SelectionTranslator
    /// Finds the pressed word in a Chinese or Japanese paragraph (the list's `wordTokenizer` does the
    /// same); tests put a scripted one here.
    @ObservationIgnored var wordTokenizer: any WordTokenizer = SystemWordTokenizer()
    /// The subscription to the engine's snapshots the model follows (its generation and task); an
    /// older one is cancelled when a new one starts, and the current one at `close`.
    @ObservationIgnored private var following = 0
    @ObservationIgnored private var follower: Task<Void, Never>?
    @ObservationIgnored private var appearanceTask: Task<Void, Never>?
    /// The appearance and settings followers' generation (one per open): an older one acts no more,
    /// and only the latest settings follower's end counts as `configFollowEnded`.
    @ObservationIgnored private var configGeneration = 0
    /// The settings have given a value since this open began (`bookLoaded` waits for one).
    @ObservationIgnored private var configArrived = false
    /// The rule's preparing delay and System check, run here (the rule has no clock and no task).
    @ObservationIgnored private var preparingTimer: Task<Void, Never>?
    @ObservationIgnored private var systemCheck: Task<Void, Never>?
    /// The rule's wait for System's languages and a Retry's shortest time, run here too.
    @ObservationIgnored private var systemWait: Task<Void, Never>?
    @ObservationIgnored private var retryRun: Task<Void, Never>?

    @ObservationIgnored private var book: Book?
    @ObservationIgnored private var engineOpen = false
    @ObservationIgnored private var closed = false
    /// The open the engine follower belongs to (one follower started per open by `bookLoaded`).
    @ObservationIgnored private var followedOpen = 0
    /// The source and target when the model closed: a reopen with the same keeps the snapshot on
    /// screen until its engine opens (another translator resets through `configChanged`).
    @ObservationIgnored private var closedWith: (source: Language?, target: Language)?
    /// System's pairs waited for at the last close, and the languages whose paragraphs' button said so,
    /// until the reopen hands them back (the type's notes).
    @ObservationIgnored private var keptWait: (pairs: [TranslationBannerRule.Pair], paragraphs: Set<Language>)?
    /// The rows of the last close's snapshot that showed a translated text (chapter → paragraph), shown
    /// where the engine has nothing yet (the type's notes say when they go).
    @ObservationIgnored private var kept: [Int: [Int: KeptRow]] = [:]
    /// The merged arrays last published for kept chapters, reused while the engine's array (`base`)
    /// is the same storage and the chapter's kept rows are unchanged, so the list's diff skips them.
    @ObservationIgnored private var keptMerged: [Int: (base: [String], rows: [Int: KeptRow], merged: [String])] = [:]
    /// The last engine snapshot, and its state as the banner last saw it.
    @ObservationIgnored private var update = TranslationUpdate()
    /// The top paragraph as last reported (the engine re-opens there after a source change).
    @ObservationIgnored private(set) var position = ReadingPosition.START
    /// The last visible range the list reported: the list does not report an unchanged range again,
    /// so the model re-sends it after every `open`.
    @ObservationIgnored private var lastRange: (start: ReadingPosition, end: ReadingPosition)?
    @ObservationIgnored private var downloads: [Language: LanguageDownload] = [:]
    @ObservationIgnored private var downloadJobs: [Language: (id: UUID, task: Task<Void, Never>)] = [:]
    /// The engine each "Download and translate" download is for (its note's provider).
    @ObservationIgnored private var downloadProviders: [Language: TranslationProvider] = [:]
    /// "A download the system cut starts again" for the "Download and translate" downloads (Core's
    /// `CutDownloadRule`, keyed by language): fed the cuts, taps, forgets and returns; its decisions
    /// carried out by `downloadCut` and `foregrounded`.
    @ObservationIgnored private var cutRule = CutDownloadRule<Language>()
    /// The app's activity (the reader's one `AppActivity`, the view model's): asked whether the app is
    /// in the background when a download is cut. The model keeps no copy of it; the banner's
    /// background flag is the banner rule's.
    @ObservationIgnored private let appActivity: any AppActivity
    /// The banner and its flags (Core's `TranslationBannerRule`): fed the engine's states and the
    /// reader's events, its effects carried out by `carryOut`.
    @ObservationIgnored private var rule = TranslationBannerRule()

    /// A reset of the engine's translations (a new open, a close, another target) was asked and the
    /// engine has not answered it yet: its translations are in the old language, never shown again.
    @ObservationIgnored private var awaitingReset = false
    @ObservationIgnored private var resetToken = 0

    /// How many opens `bookLoaded` has begun (the first and every reopen): an open that a later one
    /// or a close replaced stops at its next step. Tests read it too.
    @ObservationIgnored private(set) var opens = 0

    // For tests.
    /// An open is under way (from `bookLoaded`'s start until it returns); `untilOpened` waits for it.
    @ObservationIgnored private var opening = false
    @ObservationIgnored private var openWaiters: [CheckedContinuation<Void, Never>] = []
    /// How many times the model asked the engine to retry (or, for System, to take its languages).
    @ObservationIgnored private(set) var engineRetries = 0
    /// How many engine followers have ended.
    @ObservationIgnored private(set) var followersEnded = 0
    /// The subscription to the settings has ended.
    @ObservationIgnored private(set) var configFollowEnded = false
    /// Called with every snapshot published.
    @ObservationIgnored var didPublish: ((TranslationSnapshot) -> Void)?
    /// The reader's view model hears every write of `banner` here (old, new), in the same turn and
    /// in order, equal writes and the close's included. Set once per model, by the reader's view model
    /// (`ReaderViewModel.listen(to:)`, for the model it makes at init: the same model serves every
    /// open); a listener must not write `selection` or `banner` (it runs inside their `didSet`).
    @ObservationIgnored var onBannerChange: ((_ old: Banner, _ new: Banner) -> Void)?
    /// The reader's view model hears every write of `selection` here (old, new), in the same turn
    /// and in order. Set once per model, by the reader's view model (`ReaderViewModel.listen(to:)`);
    /// a listener must not write `selection` or `banner` (it runs inside their `didSet`).
    @ObservationIgnored var onSelectionChange: ((_ old: WordSelection?, _ new: WordSelection?) -> Void)?
    /// The reader's view model hears every write of `systemDownloadRequest` here (old, new), in the
    /// same turn. Set once per model, by the reader's view model (`ReaderViewModel.listen(to:)`); it
    /// may clear the selection (it runs inside this property's `didSet`, not the selection's), and
    /// must not write `banner`.
    @ObservationIgnored var onSystemDownloadRequestChange:
        ((_ old: SystemDownloadRequest?, _ new: SystemDownloadRequest?) -> Void)?
    /// Called once a new provider of an open book has reached the engine and the snapshot (in the same
    /// main-actor turn: what is shown at that moment is what the reader sees with the new provider).
    @ObservationIgnored var didChangeProvider: ((TranslationProvider) -> Void)?
    var isClosed: Bool { closed }
    /// This open's engine's snapshots (they end once that engine has shut down).
    var engineUpdates: AsyncStream<TranslationUpdate> { engine.updates() }

    /// For tests: returns once no open is under way (the last `bookLoaded` has returned).
    func untilOpened() async {
        guard opening else { return }
        await withCheckedContinuation { openWaiters.append($0) }
    }

    /// `settings`: tests pass their own (one that holds a write); the app passes none and the
    /// composition's are used. `appActivity`: the reader's view model's (the container's one).
    init(
        uri: String, composition: TranslationComposition, preferences: any ReadingPreferences, appearance: LiveAppearance,
        appActivity: any AppActivity, clock: any Clock<Duration> = ContinuousClock(),
        settings: (any TranslatorSettings)? = nil
    ) {
        self.uri = uri
        self.appActivity = appActivity
        self.composition = composition
        self.preferences = preferences
        self.appearance = appearance
        self.clock = clock
        target = preferences.getTargetLanguage()
        paneVisible = appearance.value.showTranslation
        (engine, useCase) = composition.makeEngine()
        selectionTranslator = SelectionTranslator(translateText: useCase)
        self.settings = Task { [composition] in
            if let settings { return settings }
            return await composition.settings
        }
        (calls, callsConsumer) = Self.queue(for: engine)
        startFollowingSettings()
        wireSelectionTranslator()
    }

    /// The engine call queue of one open: calls reach `engine` in the order sent, until it ends.
    private static func queue(for engine: ReaderTranslationEngine) -> (
        AsyncStream<@Sendable (ReaderTranslationEngine) async -> Void>.Continuation, Task<Void, Never>
    ) {
        let (stream, continuation) = AsyncStream.makeStream(of: (@Sendable (ReaderTranslationEngine) async -> Void).self)
        return (continuation, Task { for await call in stream { await call(engine) } })
    }

    /// Follows the appearance and the settings (at init and at every reopen; `close` cancels both).
    private func startFollowingSettings() {
        configArrived = false
        configFollowEnded = false
        configGeneration += 1
        let generation = configGeneration
        appearanceTask = Task { [weak self, appearance] in
            for await value in Observations({ appearance.value }) {
                guard let self, generation == configGeneration else { return }
                appearanceChanged(value)
            }
        }
        configFollower = Task { [weak self, settings = self.settings] in
            defer { if self?.configGeneration == generation { self?.configFollowEnded = true } }
            let updates = await settings.value.configUpdates()
            for await value in updates {
                guard let self, !closed, generation == configGeneration else { return }
                configChanged(value)
            }
        }
    }

    private func wireSelectionTranslator() {
        selectionTranslator.onChange = { [weak self] in self?.selection = $0 }
        selectionTranslator.readerDownload = { [weak self] source, target in
            self?.readerDownloadProgress(source, target)
        }
        // The engine runs an online translator only while the translation is shown: hidden, the
        // reader shows no banner for the pair, so the pack-missing text names none.
        selectionTranslator.readerShowsBanner = { [weak self] _, _ in
            guard let self else { return true }
            return !provider.requiresNetwork || paneVisible
        }
    }

    isolated deinit {
        close()
    }

    // MARK: - Book

    /// The book is loaded and the list will start at `position`: detects its language (off the main
    /// actor), picks the source and the target (never the book's own language), and opens the
    /// engine when there is a language to translate from — with the settings' provider, once their
    /// first value is here. On a closed model it opens it again (the type's notes): the reopen
    /// begins before the first suspension, and the engine starts at the model's own position.
    func bookLoaded(_ book: Book, at position: ReadingPosition) async {
        let reopens = closed && self.book != nil
        if closed { reopen() }
        opens += 1
        let open = opens
        opening = true
        defer { openEnded(open) }
        // An open starts where the list will; a reopen of the book it has keeps the model's own place
        // (a jump or a scroll since the close, or during the reopen, is where it is).
        if !reopens { self.position = position }
        let detector = composition.detector
        let detection = await Task.detached(priority: .userInitiated) {
            await DetectBookLanguageUseCase(detector: detector)(book)
        }.value
        await firstConfig()
        guard !closed, open == opens else { return }
        if reopens {
            // A selection made while it reopened is in this book's text: kept. What the closed engine
            // translated is never compared with the new engine's states ("more translations than
            // before"); the open below hides it anyway.
            update = TranslationUpdate()
        } else {
            // A selection (or a handle drag the list cut short: it sends no drag end) is in the old
            // book's text.
            clearSelection()
        }
        self.book = book
        self.detection = detection
        let chosen = preferences.getSourceLanguage(uri)
        chosenSource = chosen
        let source = chosen ?? Self.supported(detection)
        self.source = source
        target = Self.targetFor(source, preferences.getTargetLanguage())
        preferences.setTargetLanguage(target)
        modelStatus = .unknown
        startFollowingEngine()
        if let source {
            // Read before the open's reset, which forgets the rule's (a sheet closed while it reopened).
            let waited = (keptWait?.pairs ?? []) + rule.waitingPairs
            openEngine(book, source, keepingKept: reopens)
            if reopens {
                if systemDownloadRequest != nil { carryOut(rule.handle(.systemSheet(open: true))) }
                carryOut(rule.handle(.systemPairsKept(waited)))
            }
        }
        keptWait = nil
        publish()
    }

    /// The open that began as `open` has returned (or given way to a later one).
    private func openEnded(_ open: Int) {
        guard open == opens else { return }
        opening = false
        let waiting = openWaiters
        openWaiters = []
        waiting.forEach { $0.resume() }
    }

    /// A closed model opens again (the synchronous start of `bookLoaded`): a new engine and queue,
    /// the appearance and the settings followed again, the rule fresh, the languages read again; the
    /// snapshot kept only for the same source, target and translator (D10).
    private func reopen() {
        closed = false
        (engine, useCase) = composition.makeEngine()
        selectionTranslator = SelectionTranslator(translateText: useCase)
        wireSelectionTranslator()
        (calls, callsConsumer) = Self.queue(for: engine)
        startFollowingSettings()
        paneVisible = appearance.value.showTranslation
        carryOut(rule.handle(.opened))
        if book != nil {
            let chosen = preferences.getSourceLanguage(uri)
            chosenSource = chosen
            source = chosen ?? Self.supported(detection)
            target = Self.targetFor(source, preferences.getTargetLanguage())
        } else {
            target = preferences.getTargetLanguage()
        }
        if let was = closedWith, was.source != source || was.target != target {
            update = TranslationUpdate()
            dropKept()
            keptWait = nil
        }
        for language in keptWait?.paragraphs ?? [] { downloads[language] = .waiting }
        // The fallback strip went at the close; it comes back with the new engine's notice, not from the
        // kept snapshot (it would show, go at the open's reset and show again).
        update.notice = nil
        closedWith = nil
        publish()
    }

    /// The list's visible paragraphs (first, last; inverted for a screen with only a picture: the
    /// planner clamps).
    func visibleRange(_ start: ReadingPosition, _ end: ReadingPosition) {
        position = start
        lastRange = (start, end)
        if engineOpen { send { await $0.viewport(start: start, end: end) } }
    }

    /// A jump (chapter picker): its paragraph is translated first. A jump to a paragraph inside the
    /// range the list reported last may land on that same range, which the list does not report
    /// again: the engine then keeps that range (it starts at or before the paragraph, so the paragraph
    /// is on screen and translated with it); a jump that shows other paragraphs is reported at once.
    func jumped(to target: ReadingPosition) {
        guard let range = lastRange, Self.within(target, range) else { return visibleRange(target, target) }
        position = target
        if engineOpen { send { await $0.viewport(start: range.start, end: range.end) } }
    }

    /// Whether `p`'s paragraph lies in `range` (offsets ignored).
    private static func within(_ p: ReadingPosition, _ range: (start: ReadingPosition, end: ReadingPosition)) -> Bool {
        let at = (p.chapter, p.paragraph)
        return (range.start.chapter, range.start.paragraph) <= at && at <= (range.end.chapter, range.end.paragraph)
    }

    // MARK: - Languages

    /// The reader says what the book is written in, or nil to go back to the detected language.
    /// Remembered per book. The translations so far are kept when the language in use does not
    /// change; otherwise the engine starts again from the current position.
    func setSourceLanguage(_ language: Language?) {
        guard let book, !closed else { return }
        preferences.setSourceLanguage(uri, language)
        let newSource = language ?? Self.supported(detection)
        let unchanged = newSource == nil ? !translatable : translatable && newSource == source
        if unchanged {
            chosenSource = language
            publish()
            return
        }
        let newTarget = Self.targetFor(newSource, target)
        if newTarget != target { preferences.setTargetLanguage(newTarget) }
        chosenSource = language
        source = newSource
        target = newTarget
        modelStatus = .unknown
        clearSelection()
        if let newSource {
            openEngine(book, newSource)
        } else {
            engineOpen = false
            sendReset { await $0.close() }
        }
        publish()
    }

    /// The language to translate into (global). Downloads asked for the old one are forgotten.
    func setTargetLanguage(_ language: Language) {
        guard !closed else { return }
        preferences.setTargetLanguage(language)
        let changed = language != target
        target = language
        modelStatus = .unknown
        forgetDownloads()
        systemDownloadRequest = nil
        // The selection's translation is in the old language (Kotlin clears on every call).
        clearSelection()
        let provider = provider, visible = paneVisible
        sendReset(changed) { await $0.settingsChanged(target: language, provider: provider, paneVisible: visible) }
        publish()
    }

    /// Kotlin's `targetFor`: `current`, unless it is the book's own language: then English, or
    /// Russian for an English book.
    static func targetFor(_ source: Language?, _ current: Language) -> Language {
        guard let source, source == current else { return current }
        return source == .english ? .russian : .english
    }

    private static func supported(_ detection: SourceDetection) -> Language? {
        if case .supported(let language) = detection { return language }
        return nil
    }

    /// What the book was detected as, when the reader chose its language (`ParagraphLanguage.decide`).
    private var bookDetectedAs: String? {
        guard chosenSource != nil else { return nil }
        switch detection {
        case .supported(let language): return language.code
        case .unsupported(let code): return code
        case .unknown: return nil
        }
    }

    // MARK: - Actions

    /// The error banner's Retry. Nothing once closed.
    func retry() {
        guard !closed else { return }
        carryOut(rule.handle(.retry))
    }

    /// "Download and translate" on a paragraph in `language`, for the engine its note names (Kotlin
    /// `downloadModel(lang, provider)`): Offline HQ downloads its pack into the current target
    /// (inside background work), then the engine translates the paragraphs that waited; System asks
    /// for iOS's sheet (`systemDownloadRequest`). Ignored while that language's download runs.
    func download(_ language: Language) {
        guard !closed, book != nil else { return }
        // The note's engine, not `provider`: when System falls back to Offline HQ, the notes are
        // Offline HQ's and so is the pack (a System "download" would end at once and the paragraph
        // would be asked again for ever).
        let engine = noteProvider(language) ?? provider
        if engine == .system {
            systemDownloadRequest = SystemDownloadRequest(source: language, target: target)
            return
        }
        if case .running = downloads[language] { return }
        cutRule.handle(.tapped(language))
        downloadProviders[language] = engine
        startDownload(language)
    }

    /// The needs-download banner's Download: asks for iOS's sheet for the banner's pair.
    func downloadSystemLanguages() {
        guard !closed, case .needsDownload = banner, let pair = rule.needsDownloadPair else { return }
        systemDownloadRequest = SystemDownloadRequest(source: pair.source, target: pair.target)
    }

    /// iOS's sheet for `source` → `target` closed — downloaded, refused, or its progress dismissed
    /// while the download goes on: the system is asked again. Installed: the engine takes the
    /// languages (the paragraphs or the segment that waited are translated, no second tap). Still
    /// not installed: the pair is waited for (R-K), unless the reader has left it meanwhile (another
    /// target, translator or source). A pair the device cannot translate: the persistent failure.
    func systemDownloadFinished(_ source: Language, _ target: Language) async {
        guard !closed else { return }
        let finished = SystemDownloadRequest(source: source, target: target)
        if systemDownloadRequest == finished { systemDownloadRequest = nil }
        let status = await composition.systemStatus(source, target)
        SystemTranslationLog.status(status, source, target, asked: "after the download sheet")
        guard !closed, provider == .system, target == self.target else { return }
        let pair = TranslationBannerRule.Pair(source, target)
        let isParagraphs = rule.needsDownloadPair != pair && noteProvider(source) == .system
        guard isParagraphs || rule.needsDownloadPair == pair || source == self.source else { return }
        let answer = Self.answer(status)
        carryOut(rule.handle(.systemDownloadFinished(pair, answer)))
        if isParagraphs { showParagraphDownload(source, answer) }
    }

    /// The button of `language`'s paragraphs after the system's answer about their pair.
    private func showParagraphDownload(_ language: Language, _ answer: TranslationBannerRule.SystemAnswer) {
        downloads[language] = switch answer {
        case .installed: nil
        case .supported, .noAnswer: .waiting
        // Listed, but not a pair the device translates.
        case .unsupported: .failed
        }
        publish()
    }

    private static func answer(_ status: SystemPairStatus) -> TranslationBannerRule.SystemAnswer {
        switch status {
        case .installed: .installed
        case .supported: .supported
        case .unsupported: .unsupported
        case .noAnswer: .noAnswer
        }
    }

    /// The engine `language`'s paragraphs were noted for (`.needsModel`), nil when none is: the
    /// engine's notes, then a kept row's (its button shows before the new engine has noted it, and
    /// must download for the same engine as the real one).
    private func noteProvider(_ language: Language) -> TranslationProvider? {
        let kept = kept.values.flatMap { $0.values.compactMap(\.note) }
        for note in update.notes.values.flatMap(\.values) + kept {
            if case let .needsModel(noted, engine) = note, noted == language { return engine }
        }
        return nil
    }

    // MARK: - Translator

    /// The picker selected `p` (the settings are its only writer; the change comes back through
    /// `configUpdates`).
    func selectProvider(_ p: TranslationProvider) async {
        guard !closed else { return }
        await settings.value.select(p)
    }

    /// The key sheet's Save: the key (nil keeps the stored one) and Azure's region are stored, then
    /// `p` is selected; only then is the engine re-planned (Kotlin `configureProvider`). The key goes
    /// straight to the settings and is never kept here.
    func configureProvider(_ p: TranslationProvider, key: String?, secondary: String?) async {
        guard !closed else { return }
        let settings = await settings.value
        await settings.saveKey(p, key: key, secondary: secondary)
        guard !closed else { return }
        // The selection was translated with the old key (Kotlin clears after every save).
        clearSelection()
        // The engine runs the provider now current: re-planned with the stored key. Another one is
        // current: the provider change (from `configUpdates`) resets the engine; a re-plan here would
        // translate with the old provider in between.
        if settings.config.current == provider { invalidateEngine() }
    }

    /// The key sheet's Clear: `p`'s key is forgotten; the engine is re-planned only when `p` was the
    /// provider in use (with Offline HQ, the stored choice being gone: "Differs" 8).
    func clearProvider(_ p: TranslationProvider) async {
        guard !closed else { return }
        let settings = await settings.value
        let wasCurrent = settings.config.current == p
        await settings.clear(p)
        guard !closed, wasCurrent else { return }
        clearSelection()
        if settings.config.current == provider { invalidateEngine() }
    }

    /// The picker's "Reset counter".
    func resetUsage(_ p: TranslationProvider) async {
        guard !closed else { return }
        await settings.value.resetUsage(p)
    }

    /// The picker opens: keys and usage are read again.
    func refreshConfig() async {
        guard !closed else { return }
        await settings.value.refresh()
    }

    /// "Translate the rest of this chapter": the chapter on top (`canFillChapter` only).
    func fillChapter() {
        guard !closed, engineOpen, canFillChapter else { return }
        let chapter = position.chapter
        carryOut(rule.handle(.fillChapter))
        send { await $0.fillChapter(chapter) }
    }

    /// The settings' new value; a changed `current` reaches the engine (Kotlin's config collector:
    /// downloads forgotten, `notifyEngineSettings`).
    private func configChanged(_ value: TranslatorConfigState) {
        config = value
        configArrived = true
        let waiting = configWaiters
        configWaiters = []
        waiting.forEach { $0.resume() }
        guard value.current != provider else { return }
        provider = value.current
        modelStatus = .unknown
        forgetDownloads()
        systemDownloadRequest = nil
        // Translated by the old provider (and a drag would still use it).
        clearSelection()
        // Before the book: `bookLoaded` opens the engine with this provider.
        guard book != nil else { return }
        let target = target, provider = provider, visible = paneVisible
        sendReset { await $0.settingsChanged(target: target, provider: provider, paneVisible: visible) }
        publish()
        didChangeProvider?(provider)
    }

    /// Returns once the settings have given a value since this open began (or the model closed).
    private func firstConfig() async {
        guard !configArrived, !closed else { return }
        await withCheckedContinuation { configWaiters.append($0) }
    }

    /// The same provider with another key: the engine discards and re-plans (Kotlin `invalidate`).
    private func invalidateEngine() {
        guard book != nil else { return }
        sendReset { await $0.invalidate() }
    }

    /// Asks, without downloading anything, whether the model of the translator that answers
    /// (`answering`) is here for the reader's pair.
    func checkModel() async {
        let provider = answering
        guard !closed, translatable, !provider.requiresNetwork, let source else { return }
        let target = target
        let ready = await useCase.isReady(source, target, provider)
        guard !closed, self.source == source, self.target == target, answering == provider, translatable else { return }
        modelStatus = ready ? .downloaded : .notDownloaded
    }

    /// The app went to the background (did-enter-background from the app's `AppActivity`, forwarded
    /// by the reader's view model): the banner rule's flag. (A download the system cuts meanwhile
    /// asks `appActivity` itself.)
    func backgrounded() {
        carryOut(rule.handle(.backgrounded))
    }

    /// The app stopped being active (Control Centre, or on the way to the background): the wait for
    /// System's languages holds until `foregrounded`.
    func resignedActive() {
        carryOut(rule.handle(.resignedActive))
    }

    /// The app is active again. Back from the background (the flag is set): the engine retries a
    /// segment the system may have cut, and every "Download and translate" the system cut while away
    /// starts again (its `.part` resumes). Back from `.inactive`: only a wait for
    /// System's languages goes on, asking at once (a shown failure waits for Retry; no download waits).
    func foregrounded() {
        guard !closed else { return }
        carryOut(rule.handle(.foregrounded))
        carryOut(cutRule.handle(.returned), cut: nil)
    }

    /// The reader has gone: the engine shuts down, downloads are cancelled (and forgotten), the
    /// engine's later states are ignored. Once per open; `bookLoaded` opens the model again.
    func close() {
        guard !closed else { return }
        closed = true
        closedWith = (source, target)
        // The next return keeps what this close shows (nothing of an earlier close).
        kept = Self.keptRows(of: snapshot)
        keptMerged = [:]
        engineOpen = false
        // No lookup outlives the reader.
        clearSelection()
        following += 1
        follower?.cancel()
        follower = nil
        appearanceTask?.cancel()
        configFollower?.cancel()
        let waiting = configWaiters
        configWaiters = []
        waiting.forEach { $0.resume() }
        // With those of an earlier close that no reopen has handed back yet.
        let waited = (keptWait?.pairs ?? []) + rule.waitingPairs
        keptWait = waited.isEmpty ? nil : (waited, Set(downloads.filter { $0.value == .waiting }.keys))
        forgetDownloads()
        // A reset the closed engine never answered: its translations are in an old language.
        resetToken += 1
        if awaitingReset { update = TranslationUpdate() }
        awaitingReset = false
        calls.yield { await $0.shutdown() }
        calls.finish()
        // The banner goes (through the one write), the timer and the System check are cancelled.
        carryOut(rule.handle(.closed))
        notice = nil
        fallback = nil
        systemDownloadRequest = nil
    }

    // MARK: - Engine

    private func send(_ call: @escaping @Sendable (ReaderTranslationEngine) async -> Void) {
        guard !closed else { return }
        calls.yield(call)
    }

    /// `keepingKept`: the reopen's own open, the only reset that leaves the kept rows.
    private func openEngine(_ book: Book, _ source: Language, keepingKept: Bool = false) {
        let target = target, provider = provider, visible = paneVisible
        let start = position, detectedAs = bookDetectedAs, range = lastRange
        engineOpen = true
        sendReset(keepingKept: keepingKept) { engine in
            await engine.open(
                book: book, source: source, target: target, provider: provider, paneVisible: visible,
                start: start, bookDetectedAs: detectedAs)
            if let range { await engine.viewport(start: range.start, end: range.end) }
        }
    }

    /// Sends `call`, which makes the engine discard its translations when `resets`. Until the snapshot
    /// after it arrives the engine's translations are in the old language and are not shown: once the
    /// engine has answered the call, the model follows a new subscription, whose first value is the
    /// engine's state after the reset (a value of the old subscription still on its way to the main
    /// actor is dropped with it).
    private func sendReset(
        _ resets: Bool = true, keepingKept: Bool = false, _ call: @escaping @Sendable (ReaderTranslationEngine) async -> Void
    ) {
        guard resets else { return send(call) }
        if !keepingKept {
            dropKept()
            // The rule's reset below forgets the pairs waited for: no button says otherwise.
            keptWait = nil
            downloads = downloads.filter { $0.value != .waiting }
        }
        resetToken += 1
        awaitingReset = true
        // What the old translations' state said is over: no banner kept, no System pair pending, and
        // the first state after the reset counts even if it equals the last one seen.
        carryOut(rule.handle(.reset))
        let token = resetToken
        send { [weak self] engine in
            await call(engine)
            await self?.resetAnswered(token)
        }
    }

    private func resetAnswered(_ token: Int) {
        guard token == resetToken, awaitingReset, !closed else { return }
        startFollowingEngine(afterReset: token)
    }

    /// The rule asked the engine again (a retry, or System's languages arrived): the one place.
    private func askEngineAgain(_ ask: TranslationBannerRule.Ask) {
        engineRetries += 1
        switch ask {
        case .retry: send { await $0.retry() }
        case .languageReady(let language): send { await $0.languageReady(language) }
        }
    }

    /// Follows the engine's snapshots. `afterReset`: the reset this subscription's first value
    /// answers.
    private func startFollowingEngine(afterReset token: Int? = nil) {
        if token == nil, followedOpen == opens { return }
        followedOpen = opens
        following += 1
        let generation = following
        let updates = engine.updates()
        follower?.cancel()
        follower = Task { [weak self] in
            defer { self?.followersEnded += 1 }
            var first = true
            for await update in updates {
                guard let self, generation == following, !closed else { return }
                if first, let token, token == resetToken { awaitingReset = false }
                first = false
                receive(update)
            }
        }
    }

    /// One engine snapshot: the banner and the list's snapshot.
    func receive(_ next: TranslationUpdate) {
        guard !closed else { return }
        let before = update
        update = next
        pruneKept(next)
        let effects = rule.handle(.engineState(
            next.state, moreTranslations: Self.translatedCount(next) > Self.translatedCount(before),
            awaitingReset: awaitingReset))
        carryOut(effects.filter { $0 != .recovered })
        publish()
        // After `publish`: a selection the new notes make stale is gone before it could be asked again.
        if effects.contains(.recovered) { carryOut([.recovered]) }
    }

    /// Carries out the rule's effects in order: the one place the banner is written.
    private func carryOut(_ effects: [TranslationBannerRule.Effect]) {
        for effect in effects {
            switch effect {
            case .banner(let value):
                banner = value
            case .askEngine(let ask):
                askEngineAgain(ask)
            case .startPreparingDelay(let token):
                startPreparingDelay(token)
            case .cancelPreparingDelay:
                preparingTimer?.cancel()
                preparingTimer = nil
            case let .checkSystemPair(pair, token):
                checkSystemPair(pair, token)
            case .cancelSystemCheck:
                systemCheck?.cancel()
                systemCheck = nil
            case let .waitForSystemPairs(pairs, token, delay):
                waitForSystemPairs(pairs, token, after: delay)
            case .cancelSystemWait:
                systemWait?.cancel()
                systemWait = nil
            case .startRetryRun(let token):
                startRetryRun(token)
            case .cancelRetryRun:
                retryRun?.cancel()
                retryRun = nil
            case .recovered:
                // A failed word lookup of the reader's pair is asked once more.
                if let source { selectionTranslator.readerRecovered(source: source, target: target) }
            }
        }
    }

    /// The rule's preparing delay on the injected clock; when it is over, the engine's own current
    /// state goes to the rule (a newer value may still be on its way to this model).
    private func startPreparingDelay(_ token: Int) {
        preparingTimer?.cancel()
        let clock = clock, engine = engine
        preparingTimer = Task { [weak self] in
            do { try await clock.sleep(for: TranslationBannerRule.preparingDelay) } catch { return }
            var now: TranslationUpdate?
            for await value in engine.updates() {
                now = value
                break
            }
            guard let self, !Task.isCancelled, !self.closed else { return }
            self.carryOut(self.rule.handle(.preparingDelayElapsed(token: token, engineNow: now?.state)))
        }
    }

    /// Asks the system about the pair the engine found not downloaded (replacing a check still
    /// running); the rule decides what the answer shows, and drops it if the engine has moved on.
    private func checkSystemPair(_ pair: TranslationBannerRule.Pair, _ token: Int) {
        systemCheck?.cancel()
        systemCheck = Task { [weak self, composition] in
            let status = await composition.systemStatus(pair.source, pair.target)
            guard let self, !Task.isCancelled, !closed else { return }
            carryOut(rule.handle(.systemPairChecked(token: token, Self.answer(status))))
        }
    }

    /// One round of the wait for System's languages (R-K): after `delay` on the injected clock the
    /// system is asked about each pair (a silent query: it never downloads); the rule starts the next.
    private func waitForSystemPairs(_ pairs: [TranslationBannerRule.Pair], _ token: Int, after delay: Duration) {
        systemWait?.cancel()
        systemWait = Task { [weak self, composition, clock] in
            if delay > .zero { do { try await clock.sleep(for: delay) } catch { return } }
            var answers: [TranslationBannerRule.Pair: TranslationBannerRule.SystemAnswer] = [:]
            for pair in pairs {
                if Task.isCancelled { return }
                let status = await composition.systemStatus(pair.source, pair.target)
                if status != .supported {
                    SystemTranslationLog.status(status, pair.source, pair.target, asked: "while waiting")
                }
                answers[pair] = Self.answer(status)
            }
            guard let self, !Task.isCancelled, !closed else { return }
            for pair in pairs where downloads[pair.source] == .waiting {
                if let answer = answers[pair] { showParagraphDownload(pair.source, answer) }
            }
            carryOut(rule.handle(.systemPairsAnswered(token: token, answers)))
        }
    }

    /// A Retry's shortest time on the injected clock (R-L).
    private func startRetryRun(_ token: Int) {
        retryRun?.cancel()
        retryRun = Task { [weak self, clock] in
            do { try await clock.sleep(for: TranslationBannerRule.retryRun) } catch { return }
            guard let self, !Task.isCancelled, !closed else { return }
            carryOut(rule.handle(.retryRunElapsed(token: token)))
        }
    }

    /// The fallback strip's text (`ReaderChrome.kt` `fallbackNoticeText`): language codes upper-cased,
    /// no spaces around the arrow.
    nonisolated static func fallbackNoticeText(
        requested: TranslationProvider, servedBy: TranslationProvider, reason: FallbackReason, source: Language,
        target: Language
    ) -> String {
        switch reason {
        case .unsupportedPair:
            "\(requested.displayName) doesn't support \(source.code.uppercased())→\(target.code.uppercased()) — translated by \(servedBy.displayName)"
        case .engineUnavailable:
            "\(requested.displayName) isn't available on this device — translated by \(servedBy.displayName)"
        }
    }

    private static func translatedCount(_ update: TranslationUpdate) -> Int {
        update.translations.values.reduce(0) { sum, texts in sum + texts.count { !$0.isEmpty } }
    }

    // MARK: - Appearance

    private func appearanceChanged(_ value: ReadingAppearance) {
        guard !closed else { return }
        if value.showTranslation != paneVisible {
            paneVisible = value.showTranslation
            if !paneVisible { clearSelection() }
            let target = target, provider = provider, visible = paneVisible
            send { await $0.settingsChanged(target: target, provider: provider, paneVisible: visible) }
        }
        publish()
    }

    /// Builds the list's snapshot from the engine's last one, the downloads and the appearance.
    private func publish() {
        guard !closed else { return }
        let look = appearance.value
        let showsEngine = translatable && !awaitingReset
        // The old provider's notice goes with its translations.
        var nextNotice: String?
        var nextFallback: Fallback?
        if showsEngine, let source, case let .fallbackNotice(requested, servedBy, reason)? = update.notice {
            nextNotice = Self.fallbackNoticeText(
                requested: requested, servedBy: servedBy, reason: reason, source: source, target: target)
            nextFallback = Fallback(requested: requested, servedBy: servedBy)
        }
        if notice != nextNotice { notice = nextNotice }
        if fallback != nextFallback {
            // The model state found was another translator's: no claim until asked again.
            if (nextFallback?.servedBy ?? provider) != answering { modelStatus = .unknown }
            fallback = nextFallback
        }
        var translations = showsEngine ? update.translations : [:]
        var notes = showsEngine ? update.notes : [:]
        if translatable { overlayKept(&translations, &notes) }
        let next = TranslationSnapshot(
            shown: look.showTranslation && translatable, splitRatio: look.splitRatio,
            target: translatable ? target : nil, translations: translations, notes: notes, downloads: downloads)
        guard next != snapshot else { return }
        closeStaleSelection(from: snapshot, to: next)
        snapshot = next
        didPublish?(next)
    }

    // MARK: - Kept rows (the type's notes)

    /// A row kept across a return: its text and its note, if it had one.
    private struct KeptRow: Equatable {
        let text: String
        let note: ParagraphNote?
    }

    /// The rows of `snapshot` that show a final state: a translated text (no note, or a translated-from
    /// one), or a row shown as it is (an `original` or `needsModel` note, whatever its text). A row
    /// with neither a text nor a note (the placeholder) is not kept.
    private static func keptRows(of snapshot: TranslationSnapshot) -> [Int: [Int: KeptRow]] {
        var rows: [Int: [Int: KeptRow]] = [:]
        for (chapter, texts) in snapshot.translations {
            for (paragraph, text) in texts.enumerated() where !text.isEmpty {
                rows[chapter, default: [:]][paragraph] = KeptRow(text: text, note: snapshot.note(chapter, paragraph))
            }
        }
        for (chapter, notes) in snapshot.notes {
            for (paragraph, note) in notes where rows[chapter]?[paragraph] == nil {
                rows[chapter, default: [:]][paragraph] = KeptRow(text: snapshot.text(chapter, paragraph), note: note)
            }
        }
        return rows
    }

    private func dropKept() {
        kept = [:]
        keptMerged = [:]
    }

    /// The engine's snapshot `next` (always the reopened engine's: every other reset dropped the
    /// rows): a failure drops every kept row; a row it has a text or a note for goes for good — but
    /// only once the open's reset is answered: until then `publish` shows nothing of the engine, so a
    /// row answered by a snapshot of the first follower would show the placeholder. The subscription
    /// that answers the reset delivers the engine's current snapshot first, so nothing is missed.
    private func pruneKept(_ next: TranslationUpdate) {
        guard !kept.isEmpty else { return }
        switch next.state {
        case .error, .needsDownload: return dropKept()
        default: break
        }
        guard !awaitingReset else { return }
        for (chapter, rows) in kept {
            let texts = next.translations[chapter] ?? [], notes = next.notes[chapter] ?? [:]
            let answered = rows.keys.filter { p in
                (texts.indices.contains(p) && !texts[p].isEmpty) || notes[p] != nil
            }
            guard !answered.isEmpty else { continue }
            var left = rows
            answered.forEach { left[$0] = nil }
            kept[chapter] = left.isEmpty ? nil : left
        }
    }

    /// Puts each kept row into the shown translations. The engine has neither a text nor a note for
    /// it: `pruneKept` drops a row at the engine snapshot that answers it, before that snapshot is
    /// published (while a reset is awaited nothing of the engine is shown).
    private func overlayKept(_ translations: inout [Int: [String]], _ notes: inout [Int: [Int: ParagraphNote]]) {
        guard !kept.isEmpty else {
            keptMerged = [:]
            return
        }
        keptMerged = keptMerged.filter { kept[$0.key] != nil }
        for (chapter, rows) in kept {
            let base = translations[chapter] ?? []
            let merged: [String]
            if let cached = keptMerged[chapter], cached.rows == rows, TranslationSnapshot.sameStorage(cached.base, base) {
                merged = cached.merged
            } else {
                var texts = base
                let needed = (rows.keys.max() ?? -1) + 1
                if texts.count < needed { texts += Array(repeating: "", count: needed - texts.count) }
                for (p, row) in rows { texts[p] = row.text }
                merged = texts
                keptMerged[chapter] = (base, rows, merged)
            }
            translations[chapter] = merged
            for (p, row) in rows {
                if let note = row.note { notes[chapter, default: [:]][p] = note }
            }
        }
    }

    // MARK: - Selection hooks (`ReaderTranslationModel+Selection.swift`)

    /// The original text of the loaded book's paragraph, nil when there is no book or no such paragraph.
    func paragraphText(_ chapter: Int, _ paragraph: Int) -> String? {
        guard let book, book.chapters.indices.contains(chapter) else { return nil }
        let paragraphs = book.chapters[chapter].paragraphs
        return paragraphs.indices.contains(paragraph) ? paragraphs[paragraph] : nil
    }

    /// The reader's own download of the pack of `source` → `target`, when its engine is preparing
    /// one now (asked by the selection translator at each lookup): the pair is the book's, no reset
    /// is waiting for the engine's answer (its last state may be the old pair's), and the engine's
    /// state is a pack fetch. Its progress, read from the engine's own snapshots, ends when the
    /// engine's state leaves the fetch, however the download ended. Lazy: nothing is subscribed until
    /// a lookup that found the pack missing iterates it. A lookup only follows it; it never fetches
    /// (ruling T6-c).
    private func readerDownloadProgress(_ source: Language, _ target: Language) -> AsyncStream<Float?>? {
        guard engineOpen, !awaitingReset, source == self.source, target == self.target,
              Self.isPackFetch(update.state) else { return nil }
        let reader = ReaderDownloadProgress(engine)
        return AsyncStream(unfolding: { await reader.next() })
    }

    private static func isPackFetch(_ state: TranslationState) -> Bool {
        switch state {
        case .downloadingModel, .fetchingModel: true
        default: false
        }
    }

    // MARK: - Downloads

    private func startDownload(_ language: Language) {
        let id = UUID()
        let target = target
        downloads[language] = .running(nil)
        publish()
        let stream = composition.download(language, target, provider: downloadProviders[language] ?? provider)
        let task = Task { [weak self] in
            do {
                for try await progress in stream {
                    guard let self, self.isCurrent(language, id) else { return }
                    self.downloads[language] = .running(progress)
                    self.publish()
                }
            } catch {
                guard let self, self.isCurrent(language, id), !Task.isCancelled else { return }
                if error is BackgroundWorkCutError {
                    self.downloadCut(language)
                } else {
                    self.downloadJobs[language] = nil
                    self.downloads[language] = .failed
                    self.publish()
                }
                return
            }
            guard let self, self.isCurrent(language, id), !Task.isCancelled else { return }
            self.downloadJobs[language] = nil
            self.downloads[language] = nil
            self.publish()
            self.send { await $0.languageReady(language) }
        }
        downloadJobs[language] = (id, task)
    }

    private func isCurrent(_ language: Language, _ id: UUID) -> Bool {
        !closed && downloadJobs[language]?.id == id
    }

    /// The system cut the download (background time ran out): not an error. Whether the app is away
    /// is asked of `appActivity` now; `cutRule` decides.
    private func downloadCut(_ language: Language) {
        downloadJobs[language] = nil
        carryOut(cutRule.handle(.cut(language, away: appActivity.phase == .background)), cut: language)
    }

    /// Carries out `cutRule`'s decision about `language`'s cut (nil: a return). Waiting, the button
    /// keeps saying "Downloading…" (`downloads` stays `.running`, taps are ignored); started again,
    /// each language downloads from its `.part`; given up, the button shows the failure.
    private func carryOut(_ decision: CutDownloadRule<Language>.Decision, cut language: Language?) {
        switch decision {
        case .none, .wait:
            break
        case .startAgain(let languages):
            languages.forEach(startDownload)
        case .giveUp:
            guard let language else { return }
            downloads[language] = .failed
            publish()
        }
    }

    /// Downloads were asked for one target; under another their progress or failure would show for a
    /// pair never asked for. A pack half-downloaded resumes when it is asked for again.
    private func forgetDownloads() {
        for job in downloadJobs.values { job.task.cancel() }
        downloadJobs = [:]
        cutRule.handle(.forgottenAll)
        downloadProviders = [:]
        downloads = [:]
    }
}

/// The engine's pack-fetch progress, one value per snapshot while its state is a fetch (nil when it
/// ends). Iterated by one consumer at a time (`AsyncStream(unfolding:)` calls `next` serially); the
/// subscription starts at the first `next`.
private final class ReaderDownloadProgress: @unchecked Sendable {
    private let engine: ReaderTranslationEngine
    private var updates: AsyncStream<TranslationUpdate>.AsyncIterator?

    init(_ engine: ReaderTranslationEngine) {
        self.engine = engine
    }

    /// The next progress (`.some(nil)`: unknown), or nil once the engine is no longer fetching.
    func next() async -> Float?? {
        if updates == nil { updates = engine.updates().makeAsyncIterator() }
        guard let update = await updates?.next() else { return nil }
        switch update.state {
        case .downloadingModel(let progress), .fetchingModel(let progress): return .some(progress)
        default: return nil
        }
    }
}

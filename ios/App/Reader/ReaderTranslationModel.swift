import Foundation
import MirrolitCore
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
/// - The banner (`Banner`): "Preparing translation…" only for a download in progress (progress below
///   1) or once the state has stayed `downloadingModel` without such a progress for 300 ms ("Differs"
///   3); a failure shows the use case's message.
/// - A trip to the background ("Differs" 5, ruling R7, final form): the system can cut a pack
///   download inside a segment; the engine then reports "Translation failed" for the system's own cut,
///   before or after the return. `backgrounded()` sets a one-shot flag. While it is set and the app
///   has not returned, a non-persistent failure is neither shown nor retried (the engine waits). The
///   return (`foregrounded()` with the flag set) asks the engine to `retry`. After the return the
///   first non-persistent failure is not shown but answered with one `retry`, which clears the flag.
///   A new translation, or a persistent failure (shown), clears the flag at any time. Without the
///   flag (a return from `.inactive`) the return does nothing: a shown failure waits for Retry.
/// - A "Download and translate" the system cut waits for the return while the app is away; cut while
///   the app is active, it starts again at most once per tap.
/// - After `close` nothing of the engine is read any more and no download runs.
@MainActor
@Observable
final class ReaderTranslationModel {
    enum Banner: Equatable {
        case none
        /// A pack is being prepared: its percentage, or nil when unknown.
        case preparing(Int?)
        case translating(Int)
        case failed(String)
    }

    /// Whether the on-device pack for the reader's pair is here (asked by `checkModel`).
    enum ModelStatus: Equatable {
        case unknown, downloaded, notDownloaded

        /// The picker's status line ("Differs" 9); nil makes no claim.
        var line: String? {
            switch self {
            case .unknown: nil
            case .downloaded: "OFFLINE HQ · DOWNLOADED"
            case .notDownloaded: "OFFLINE HQ · NOT DOWNLOADED"
            }
        }
    }

    /// How long a `downloadingModel` state without a progress below 1 must last before the banner
    /// says "Preparing translation…" (an installed pack passes through it on every segment).
    static let preparingDelay = Duration.milliseconds(300)

    /// What the book's text was detected as (recomputed on every open; never stored).
    private(set) var detection: SourceDetection = .unknown
    /// The reader's choice of the book's language (stored per book), nil for "Automatic".
    private(set) var chosenSource: Language?
    /// The language translated from: the choice, else the detected one when supported.
    private(set) var source: Language?
    private(set) var target: Language
    private(set) var snapshot: TranslationSnapshot = .off
    private(set) var banner: Banner = .none
    private(set) var modelStatus: ModelStatus = .unknown

    /// False for a book in a language the translators lack (or none detected) until the reader picks one.
    var translatable: Bool {
        if chosenSource != nil { return true }
        if case .supported = detection { return true }
        return false
    }

    @ObservationIgnored let uri: String
    @ObservationIgnored private let composition: TranslationComposition
    @ObservationIgnored private let preferences: any ReadingPreferences
    @ObservationIgnored private let appearance: LiveAppearance
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let engine: ReaderTranslationEngine
    @ObservationIgnored private let useCase: TranslateTextUseCase
    @ObservationIgnored private let calls: AsyncStream<@Sendable (ReaderTranslationEngine) async -> Void>.Continuation
    @ObservationIgnored private var callsConsumer: Task<Void, Never>?
    /// The subscription to the engine's snapshots the model follows (its generation and task); an
    /// older one is cancelled when a new one starts, and the current one at `close`.
    @ObservationIgnored private var following = 0
    @ObservationIgnored private var follower: Task<Void, Never>?
    @ObservationIgnored private var appearanceTask: Task<Void, Never>?
    @ObservationIgnored private var preparingTimer: Task<Void, Never>?

    @ObservationIgnored private var book: Book?
    @ObservationIgnored private var provider = TranslationProvider.bergamot
    @ObservationIgnored private var engineOpen = false
    @ObservationIgnored private var closed = false
    /// The last engine snapshot, and its state as the banner last saw it.
    @ObservationIgnored private var update = TranslationUpdate()
    @ObservationIgnored private var paneVisible: Bool
    /// The top paragraph as last reported (the engine re-opens there after a source change).
    @ObservationIgnored private var position = ReadingPosition.START
    /// The last visible range the list reported: the list does not report an unchanged range again,
    /// so the model re-sends it after every `open`.
    @ObservationIgnored private var lastRange: (start: ReadingPosition, end: ReadingPosition)?
    @ObservationIgnored private var downloads: [Language: LanguageDownload] = [:]
    @ObservationIgnored private var downloadJobs: [Language: (id: UUID, task: Task<Void, Never>)] = [:]
    /// "Download and translate" downloads the system cut in the background: asked again when active.
    @ObservationIgnored private var cutDownloads: Set<Language> = []
    /// Languages whose download was cut while the app was active and started again since the last tap.
    @ObservationIgnored private var restartedOnce: Set<Language> = []
    @ObservationIgnored private var appActive = true
    /// Ruling R7 (refined): set when the scene goes to the background; see the type's notes.
    @ObservationIgnored private var cutByBackground = false
    /// The app came back since `cutByBackground` was set.
    @ObservationIgnored private var returnedSinceCut = false
    /// The engine was asked to retry: its next state counts as a change even when it equals the last
    /// one received (the same error again, the states between skipped by the newest-only stream).
    @ObservationIgnored private var retryAsked = false

    /// A reset of the engine's translations (a new open, a close, another target) was asked and the
    /// engine has not answered it yet: its translations are in the old language, never shown again.
    @ObservationIgnored private var awaitingReset = false
    @ObservationIgnored private var resetToken = 0

    // For tests.
    /// How many times the model asked the engine to retry.
    @ObservationIgnored private(set) var engineRetries = 0
    /// How many engine followers have ended.
    @ObservationIgnored private(set) var followersEnded = 0
    /// Called with every snapshot published.
    @ObservationIgnored var didPublish: ((TranslationSnapshot) -> Void)?
    /// Called with every banner set.
    @ObservationIgnored var didChangeBanner: ((Banner) -> Void)?
    var isClosed: Bool { closed }
    /// The engine's snapshots (they end once the engine has shut down).
    var engineUpdates: AsyncStream<TranslationUpdate> { engine.updates() }

    init(
        uri: String, composition: TranslationComposition, preferences: any ReadingPreferences, appearance: LiveAppearance,
        clock: any Clock<Duration> = ContinuousClock()
    ) {
        self.uri = uri
        self.composition = composition
        self.preferences = preferences
        self.appearance = appearance
        self.clock = clock
        target = preferences.getTargetLanguage()
        paneVisible = appearance.value.showTranslation
        (engine, useCase) = composition.makeEngine()
        let (stream, continuation) = AsyncStream.makeStream(of: (@Sendable (ReaderTranslationEngine) async -> Void).self)
        calls = continuation
        callsConsumer = Task { [engine] in
            for await call in stream { await call(engine) }
        }
        appearanceTask = Task { [weak self, appearance] in
            for await value in Observations({ appearance.value }) {
                guard let self else { return }
                appearanceChanged(value)
            }
        }
    }

    isolated deinit {
        close()
    }

    // MARK: - Book

    /// The book is loaded and the list will start at `position`: detects its language (off the main
    /// actor), picks the source and the target (never the book's own language), and opens the
    /// engine when there is a language to translate from.
    func bookLoaded(_ book: Book, at position: ReadingPosition) async {
        guard !closed else { return }
        let detector = composition.detector
        let detection = await Task.detached(priority: .userInitiated) {
            await DetectBookLanguageUseCase(detector: detector)(book)
        }.value
        let provider = await composition.settings.config.current
        guard !closed else { return }
        self.book = book
        self.provider = provider
        self.position = position
        self.detection = detection
        let chosen = preferences.getSourceLanguage(uri)
        chosenSource = chosen
        let source = chosen ?? Self.supported(detection)
        self.source = source
        target = Self.targetFor(source, preferences.getTargetLanguage())
        preferences.setTargetLanguage(target)
        modelStatus = .unknown
        startFollowingEngine()
        if let source { openEngine(book, source) }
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

    /// The error banner's Retry.
    func retry() {
        retryEngine()
    }

    /// "Download and translate" on a paragraph in `language`: downloads its pack into the current
    /// target (inside background work), then has the engine translate the paragraphs that waited.
    /// Ignored while that language's download runs.
    func download(_ language: Language) {
        guard !closed, book != nil else { return }
        if case .running = downloads[language] { return }
        restartedOnce.remove(language)
        startDownload(language)
    }

    /// Asks, without downloading anything, whether the pack for the reader's pair is here.
    func checkModel() async {
        guard !closed, translatable, !provider.requiresNetwork, let source else { return }
        let target = target, provider = provider
        let ready = await useCase.isReady(source, target, provider)
        guard !closed, self.source == source, self.target == target, self.provider == provider, translatable else { return }
        modelStatus = ready ? .downloaded : .notDownloaded
    }

    /// The scene went to the background: a download the system cuts meanwhile is asked again.
    func backgrounded() {
        appActive = false
        cutByBackground = true
        returnedSinceCut = false
    }

    /// The app is active again. Back from the background (the flag is set): the engine retries a
    /// segment the system may have cut, and every "Download and translate" the system cut starts
    /// again (its `.part` resumes). Back from `.inactive`: nothing (a shown failure waits for Retry).
    func foregrounded() {
        appActive = true
        guard !closed else { return }
        if cutByBackground, !returnedSinceCut {
            returnedSinceCut = true
            retryEngine()
        }
        resumeCutDownloads()
    }

    /// The reader has gone: the engine shuts down, downloads are cancelled, the engine's later
    /// states are ignored. Once.
    func close() {
        guard !closed else { return }
        closed = true
        engineOpen = false
        preparingTimer?.cancel()
        following += 1
        follower?.cancel()
        follower = nil
        appearanceTask?.cancel()
        for job in downloadJobs.values { job.task.cancel() }
        downloadJobs = [:]
        cutDownloads = []
        calls.yield { await $0.shutdown() }
        calls.finish()
        banner = .none
    }

    // MARK: - Engine

    private func send(_ call: @escaping @Sendable (ReaderTranslationEngine) async -> Void) {
        guard !closed else { return }
        calls.yield(call)
    }

    private func openEngine(_ book: Book, _ source: Language) {
        let target = target, provider = provider, visible = paneVisible
        let start = position, detectedAs = bookDetectedAs, range = lastRange
        engineOpen = true
        sendReset { engine in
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
    private func sendReset(_ resets: Bool = true, _ call: @escaping @Sendable (ReaderTranslationEngine) async -> Void) {
        guard resets else { return send(call) }
        resetToken += 1
        awaitingReset = true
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

    /// Asks the engine again; its next state counts as a change (`retryAsked`).
    private func retryEngine() {
        retryAsked = true
        engineRetries += 1
        send { await $0.retry() }
    }

    /// Follows the engine's snapshots. `afterReset`: the reset this subscription's first value
    /// answers.
    private func startFollowingEngine(afterReset token: Int? = nil) {
        if token == nil, following > 0 { return }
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
        if cutByBackground, Self.translatedCount(next) > Self.translatedCount(before) {
            cutByBackground = false
        }
        if next.state != before.state || retryAsked {
            retryAsked = false
            stateChanged(next.state)
        }
        publish()
    }

    private func stateChanged(_ state: TranslationState) {
        switch state {
        case .idle:
            setBanner(.none)
        case .translating(let progress):
            setBanner(.translating(progress))
        // The engine publishes a fetch as `downloadingModel`; `fetchingModel` is read the same way.
        case .downloadingModel(let progress), .fetchingModel(let progress):
            if let progress, progress.isFinite, progress < 1 {
                setBanner(.preparing(Int(max(progress, 0) * 100)))
            } else if preparingTimer == nil {
                // An installed pack passes through here on every segment: shown only if it lasts.
                // When the delay is over, the engine's own current state decides: a newer value may
                // still be on its way to this model. If the engine has moved on, the timer watches
                // again for as long as this model still says `downloadingModel`: a later value equal
                // to this one (the engine back in `downloadingModel`, the states between skipped by
                // the newest-only stream) changes no state here and would start no timer.
                let clock = clock, engine = engine
                preparingTimer = Task { [weak self] in
                    while true {
                        do { try await clock.sleep(for: Self.preparingDelay) } catch { return }
                        var now: TranslationUpdate?
                        for await value in engine.updates() {
                            now = value
                            break
                        }
                        guard let self, !Task.isCancelled, !self.closed,
                              case .downloadingModel = self.update.state else { return }
                        if case .downloadingModel = now?.state {
                            self.setBanner(.preparing(nil))
                            return
                        }
                    }
                }
            }
        case let .error(message, persistent, _):
            if cutByBackground, !persistent {
                // Most likely the system's own cut of a download in the background: not shown.
                setBanner(.none)
                if returnedSinceCut {
                    // Back already: asked again once, then the flag is spent.
                    cutByBackground = false
                    retryEngine()
                }
                // Still away: the return asks again.
                return
            }
            cutByBackground = false
            setBanner(.failed(message))
        case let .needsDownload(source, target, _):
            // System's languages are not downloaded: shown as a failure until Plan 2C Task 7 gives it
            // its own banner and the button that opens iOS's download sheet. Never retried by itself,
            // and the background flag is left alone (no cut download to account for).
            setBanner(.failed("System translation needs the \(source.displayName) and \(target.displayName) languages"))
        case .partial, .fallbackNotice:
            break
        }
    }

    private func setBanner(_ value: Banner) {
        preparingTimer?.cancel()
        preparingTimer = nil
        if banner != value { didChangeBanner?(value) }
        banner = value
    }

    private static func translatedCount(_ update: TranslationUpdate) -> Int {
        update.translations.values.reduce(0) { sum, texts in sum + texts.count { !$0.isEmpty } }
    }

    // MARK: - Appearance

    private func appearanceChanged(_ value: ReadingAppearance) {
        guard !closed else { return }
        if value.showTranslation != paneVisible {
            paneVisible = value.showTranslation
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
        let next = TranslationSnapshot(
            shown: look.showTranslation && translatable, splitRatio: look.splitRatio,
            target: translatable ? target : nil,
            translations: showsEngine ? update.translations : [:], notes: showsEngine ? update.notes : [:],
            downloads: downloads)
        guard next != snapshot else { return }
        snapshot = next
        didPublish?(next)
    }

    // MARK: - Downloads

    private func startDownload(_ language: Language) {
        let id = UUID()
        let target = target
        downloads[language] = .running(nil)
        cutDownloads.remove(language)
        publish()
        let stream = composition.download(language, target, provider: .bergamot)
        let task = Task { [weak self] in
            do {
                for try await progress in stream {
                    guard let self, self.isCurrent(language, id) else { return }
                    self.downloads[language] = .running(progress)
                    self.publish()
                }
            } catch {
                guard let self, self.isCurrent(language, id), !Task.isCancelled else { return }
                if error is CancellationError {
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

    /// The system cut the download (background time ran out): not an error. Its button keeps saying
    /// "Downloading…" and it is asked again when the app returns. Cut while the app is active, it
    /// starts again at once, but only once per tap: a second such cut is a failure (no loop).
    private func downloadCut(_ language: Language) {
        downloadJobs[language] = nil
        guard appActive else {
            cutDownloads.insert(language)
            return
        }
        if restartedOnce.contains(language) {
            downloads[language] = .failed
            publish()
        } else {
            restartedOnce.insert(language)
            startDownload(language)
        }
    }

    private func resumeCutDownloads() {
        let cut = cutDownloads
        for language in Language.allCases where cut.contains(language) { startDownload(language) }
    }

    /// Downloads were asked for one target; under another their progress or failure would show for a
    /// pair never asked for. A pack half-downloaded resumes when it is asked for again.
    private func forgetDownloads() {
        for job in downloadJobs.values { job.task.cancel() }
        downloadJobs = [:]
        cutDownloads = []
        restartedOnce = []
        downloads = [:]
    }
}

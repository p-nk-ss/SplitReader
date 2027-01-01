import Foundation

/// A snapshot of the translated paragraphs and the foreground translation banner
/// (`presentation/reader/ReaderTranslationEngine.kt`'s `TranslationUpdate`). `notice` is a
/// `.fallbackNotice` while the chosen provider cannot serve the pair or the device and another engine
/// translates instead; a reset (a target or provider change, `invalidate`, a new `open`) clears it.
/// An `.error` in `state` keeps its `persistent` and `short` (Android drops them); a `.needsDownload`
/// reaches it unchanged.
public struct TranslationUpdate: Equatable, Sendable {
    /// Chapter → its paragraphs' translations; "" = not translated (yet).
    public var translations: [Int: [String]]
    public var state: TranslationState
    public var notice: TranslationState?
    /// Chapter → paragraph → why its translation is not an ordinary one; absent for most.
    public var notes: [Int: [Int: ParagraphNote]]

    public init(
        translations: [Int: [String]] = [:],
        state: TranslationState = .idle,
        notice: TranslationState? = nil,
        notes: [Int: [Int: ParagraphNote]] = [:]
    ) {
        self.translations = translations
        self.state = state
        self.notice = notice
        self.notes = notes
    }
}

/// The reader's translation engine. Translation follows the viewport: what is on screen first, then
/// the rest of a chapter the reader asked to fill, then a bounded look-ahead and look-behind
/// (`TranslationPlanner.windowPlan`). Translated paragraphs are never asked again.
///
/// Callers only report facts (the book, the languages and provider, whether the pane is visible, the
/// visible span); the engine owns the rest: it remembers the last viewport, re-plans after a
/// language or provider change (which discards translations), keeps its work when the pane is merely
/// hidden, stops network engines while it is hidden, and runs one segment at a time.
///
/// Concurrency (Kotlin's event channel and loop are the actor): every call handles its event, then
/// steps, with no suspension in between. A segment runs as a task that iterates
/// `TranslateTextUseCase`'s stream and hands each state back tagged with the `epoch` it started
/// under (bumped on every reset: a late result in the old language is dropped) and its `seq` (bumped
/// on every launch and cancel: a "done" from a cancelled segment cannot end its successor).
///
/// Errors: a failure in the visible window or a chapter fill shows in the banner and stops work until
/// `retry` or a new `viewport` (a persistent one only until `retry`). A failure in the silent
/// look-ahead/behind pauses only background work until the next event. A `.needsDownload` (System's
/// languages not downloaded) is a persistent error: work stops until `retry`, `languageReady` or a
/// reset.
///
/// Downloads: the look-ahead/behind shows no banner of its own, so its segment's check of an
/// installed pack (`.downloadingModel`, every segment of an on-device engine starts with one) stays
/// silent. A pack really being downloaded (`.fetchingModel`: a first download, or a repair) is shown
/// whatever segment asked for it (nothing is downloaded silently, Plan 2C "Differs" 7), published as
/// `.downloadingModel`; in a look-ahead it is the banner until the segment's next paragraph arrives
/// or the segment ends.
public actor ReaderTranslationEngine {
    private let translateText: TranslateTextUseCase
    private let output = TranslationUpdates(TranslationUpdate())

    public init(translateText: TranslateTextUseCase) {
        self.translateText = translateText
    }

    deinit {
        running?.cancel()
        output.finish()
    }

    /// The current snapshot first, then every new one; a slow consumer may skip intermediate
    /// snapshots but always gets the latest. Ends at `shutdown`.
    public nonisolated func updates() -> AsyncStream<TranslationUpdate> {
        output.subscribe()
    }

    /// Opens `book` with a clean slate. `start` seeds the remembered viewport (the restored reading
    /// position), so the first request is that paragraph, not the book's start. `bookDetectedAs`:
    /// what the book was detected as, when the reader chose another `source` (`ParagraphLanguage.decide`).
    public func open(
        book: Book,
        source: Language,
        target: Language,
        provider: TranslationProvider,
        paneVisible: Bool,
        start: ReadingPosition = .START,
        bookDetectedAs: String? = nil
    ) {
        send(.open(book, source, target, provider, paneVisible, start, bookDetectedAs))
    }

    /// Stops all work and drops every translation: the book is open but not translatable.
    public func close() { send(.close) }

    public func viewport(start: ReadingPosition, end: ReadingPosition) { send(.viewport(start, end)) }

    public func settingsChanged(target: Language, provider: TranslationProvider, paneVisible: Bool) {
        send(.settings(target, provider, paneVisible))
    }

    public func fillChapter(_ chapter: Int) { send(.fill(chapter)) }

    public func retry() { send(.retry) }

    /// The on-device pack for `language` was downloaded at the reader's request: the paragraphs shown
    /// untranslated for want of it (`ParagraphNote.needsModel`) are translated now.
    public func languageReady(_ language: Language) { send(.languageReady(language)) }

    /// The effective translator changed without the provider choice changing (a key set or
    /// cleared): discard all translations and re-plan the remembered viewport.
    public func invalidate() { send(.invalidate) }

    /// Cancels the running segment and ends every `updates()` stream; every later call does nothing.
    public func shutdown() {
        guard !isShutDown else { return }
        cancelRunning()
        isShutDown = true
        output.finish()
        resumeIdleWaiters()
    }

    // MARK: - Events

    /// Internal, not private, for tests only: they hand the engine a partial of an old epoch (a
    /// segment's `send` already on its way when a reset ran) through `send`.
    enum Event {
        case open(Book, Language, Language, TranslationProvider, Bool, ReadingPosition, String?)
        case close
        case viewport(ReadingPosition, ReadingPosition)
        case settings(Language, TranslationProvider, Bool)
        case fill(Int)
        case retry
        case invalidate
        case languageReady(Language)
        /// `seq`: the segment that translated it (a partial's note is weighed against `readyAt`).
        case partial(epoch: Int, seq: Int, chapter: Int, index: Int, text: String, note: ParagraphNote?)
        /// `fetching`: a pack really being downloaded (`.fetchingModel`), shown for every segment.
        case downloading(seq: Int, progress: Float?, fetching: Bool)
        case notice(epoch: Int, value: TranslationState)
        /// `error` is the segment's `.error` (or `.needsDownload`) state, nil when it ended well.
        case segmentDone(seq: Int, error: TranslationState?)
    }

    private enum Kind { case visible, fill, background }

    private struct Work {
        let segment: TranslationSegment
        let kind: Kind
    }

    /// Kotlin's `"Translation failed"` for a stray cancellation (`e.message ?: …`).
    static let TRANSLATION_FAILED = "Translation failed"

    /// Chapter-fill chunk size: small enough that a new viewport preempts within one chunk.
    static let FILL_CHUNK = 8

    // MARK: - Actor state

    private var book: Book?
    private var source = Language.english
    private var target = Language.english
    private var provider = TranslationProvider.bergamot
    private var paneVisible = true
    private var start = ReadingPosition.START
    private var end = ReadingPosition.START
    private var results: [Int: [String]] = [:]
    private var translated: [Int: Set<Int>] = [:]
    private var snapshot: [Int: [String]] = [:]
    private var notes: [Int: [Int: ParagraphNote]] = [:]
    private var bookDetectedAs: String?
    /// Languages whose pack arrived (`languageReady`) since the last reset, with the `seq` then: a
    /// segment of that `seq` or older was launched before the pack was there.
    private var readyAt: [Language: Int] = [:]
    private var fill: Int?
    private var foregroundError: TranslationState?
    private var foregroundErrorPersistent = false
    private var backgroundPaused = false
    private var banner = TranslationState.idle
    private var notice: TranslationState?
    /// Every reset of the translations moves it on; a partial of an older one is dropped. Readable by tests.
    private(set) var epoch = 0
    private var seq = 0
    private var running: Task<Void, Never>?
    private var current: Work?
    private var doneInSegment = 0
    private var isShutDown = false
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []

    /// Kotlin's `handle(event); step()`, with no suspension in between. Internal for tests (see `Event`).
    func send(_ event: Event) {
        guard !isShutDown else { return }
        handle(event)
        step()
        if running == nil { resumeIdleWaiters() }
    }

    private func handle(_ event: Event) {
        switch event {
        case let .open(book, source, target, provider, paneVisible, start, bookDetectedAs):
            cancelRunning()
            self.book = book
            self.source = source
            self.target = target
            self.provider = provider
            self.paneVisible = paneVisible
            self.start = start
            self.end = start
            self.bookDetectedAs = bookDetectedAs
            discardTranslations()
        case .close:
            cancelRunning()
            book = nil
            discardTranslations()
        case let .viewport(start, end):
            if book == nil { return }
            self.start = start
            self.end = end
            // A persistent error (no or invalid key) won't resolve itself on scroll: clearing it
            // would silently re-fire the same failing request on every viewport.
            if !foregroundErrorPersistent { foregroundError = nil }
            backgroundPaused = false
        case let .settings(target, provider, paneVisible):
            let reset = target != self.target || provider != self.provider
            self.target = target
            self.provider = provider
            self.paneVisible = paneVisible
            if book == nil { return }
            if reset {
                cancelRunning()
                discardTranslations()
            } else if !gateOpen() {
                cancelRunning()
            }
            backgroundPaused = false
        case let .fill(chapter):
            guard let book, book.chapters.indices.contains(chapter) else { return }
            if !book.chapters[chapter].paragraphs.isEmpty { fill = chapter }
            foregroundError = nil
            foregroundErrorPersistent = false
            backgroundPaused = false
        case .retry:
            if book == nil { return }
            foregroundError = nil
            foregroundErrorPersistent = false
            backgroundPaused = false
        case .invalidate:
            if book == nil { return }
            cancelRunning()
            discardTranslations()
        case let .partial(epoch, seq, chapter, index, text, note):
            if epoch != self.epoch { return }
            // From a segment launched before the pack arrived: checked for it just before, not an
            // answer any more. Left untranslated, the paragraph is planned again and translated with
            // the pack. A later segment's "needs model" is an answer (the language was removed
            // again): the paragraph keeps its note and its button, and is not planned again.
            if case .needsModel(let language, _) = note, let ready = readyAt[language], seq <= ready { return }
            guard let book, book.chapters.indices.contains(chapter) else { return }
            let size = book.chapters[chapter].paragraphs.count
            var list = results[chapter] ?? Array(repeating: "", count: size)
            if list.indices.contains(index) { list[index] = text }
            results[chapter] = list
            translated[chapter, default: []].insert(index)
            snapshot[chapter] = list
            let chapterNotes = notes[chapter] ?? [:]
            var updated = chapterNotes
            if let note { updated[index] = note } else { updated[index] = nil }
            if updated != chapterNotes { notes[chapter] = updated }
            if let work = current, work.kind != .background {
                doneInSegment += 1
                banner = .translating(progressOf(work))
            } else if case .downloadingModel = banner {
                banner = .idle  // a look-ahead's download is over
            }
            publish()
        case let .languageReady(language):
            readyAt[language] = seq
            // Only the waiting paragraphs become untranslated again: the planner asks for them again
            // (on screen first). Their original stays in place until the translation replaces it.
            for (chapter, chapterNotes) in notes {
                let waiting = chapterNotes.compactMap { index, note -> Int? in
                    if case .needsModel(let l, _) = note, l == language { return index }
                    return nil
                }
                translated[chapter]?.subtract(waiting)
            }
            foregroundError = nil
            foregroundErrorPersistent = false
            backgroundPaused = false
        case let .downloading(seq, progress, fetching):
            if seq != self.seq { return }
            if current?.kind != .background || fetching { setBanner(.downloadingModel(progress)) }
        case let .notice(epoch, value):
            if epoch != self.epoch { return }
            notice = value
            publish()
        case let .segmentDone(seq, error):
            if seq != self.seq { return }
            let kind = current?.kind
            running = nil
            current = nil
            if let error {
                if kind == .background {
                    backgroundPaused = true
                } else {
                    foregroundError = error
                    switch error {
                    case .error(_, let persistent, _, _): foregroundErrorPersistent = persistent
                    case .needsDownload: foregroundErrorPersistent = true
                    default: break
                    }
                    setBanner(error)
                }
            }
        }
    }

    /// Starts the next piece of work if nothing runs and nothing blocks it.
    private func step() {
        guard let book else { return }
        if running != nil || foregroundError != nil { return }
        if !gateOpen() {
            setBanner(.idle)
            return
        }
        if let fill, isChapterDone(fill) { self.fill = nil }
        let plan = plan(book)
        let next = backgroundPaused ? plan.first { $0.kind != .background } : plan.first
        guard let next else {
            setBanner(.idle)
            return
        }
        if next.kind == .background && banner != .idle { setBanner(.idle) }
        launch(book, next)
    }

    /// Visible paragraphs, then the chapter fill (chunked), then look-ahead/behind.
    private func plan(_ book: Book) -> [Work] {
        let sizes = book.chapters.map(\.paragraphs.count)
        let window = TranslationPlanner.windowPlan(
            visibleStartChapter: start.chapter, visibleStartPara: start.paragraph,
            visibleEndChapter: end.chapter, visibleEndPara: end.paragraph,
            chapterSizes: sizes, isTranslated: isTranslated
        )
        let visible = window.filter(\.foreground).map { Work(segment: $0, kind: .visible) }
        let background = window.filter { !$0.foreground }.map { Work(segment: $0, kind: .background) }
        let filling = fill.map { fillSegments($0, sizes[$0]) }?.map { Work(segment: $0, kind: .fill) } ?? []
        return visible + filling + background
    }

    /// Untranslated runs of `chapter`, cut into chunks of at most `FILL_CHUNK` so a scroll can preempt.
    private func fillSegments(_ chapter: Int, _ size: Int) -> [TranslationSegment] {
        var out: [TranslationSegment] = []
        var runStart = -1
        func close(_ endExclusive: Int) {
            if runStart < 0 { return }
            var s = runStart
            while s < endExclusive {
                let e = min(s + Self.FILL_CHUNK, endExclusive) - 1
                out.append(TranslationSegment(chapterIndex: chapter, start: s, endInclusive: e, foreground: true))
                s = e + 1
            }
            runStart = -1
        }
        for i in 0..<size {
            if isTranslated(chapter, i) { close(i) } else if runStart < 0 { runStart = i }
        }
        close(size)
        return out
    }

    private func launch(_ book: Book, _ work: Work) {
        seq += 1
        let mySeq = seq
        let myEpoch = epoch
        current = work
        doneInSegment = 0
        if work.kind != .background { setBanner(.translating(progressOf(work))) }
        let segment = work.segment
        let paragraphs = book.chapters[segment.chapterIndex].paragraphs
        let expected = segment.endInclusive - segment.start + 1
        let stream = translateText(
            paragraphs: paragraphs, sourceLanguage: source, targetLanguage: target, provider: provider,
            startIndex: segment.start, endIndex: segment.endInclusive, bookDetectedAs: bookDetectedAs
        )
        running = Task { [weak self] in
            var error: TranslationState?
            var answered = Set<Int>()
            for await state in stream {
                guard let self else { return }
                switch state {
                case let .partial(index, text, note):
                    answered.insert(index)
                    await self.send(.partial(
                        epoch: myEpoch, seq: mySeq, chapter: segment.chapterIndex, index: index, text: text, note: note))
                case let .downloadingModel(progress):
                    await self.send(.downloading(seq: mySeq, progress: progress, fetching: false))
                case let .fetchingModel(progress):
                    await self.send(.downloading(seq: mySeq, progress: progress, fetching: true))
                case .fallbackNotice:
                    await self.send(.notice(epoch: myEpoch, value: state))
                case .error, .needsDownload:
                    error = state
                default:
                    break
                }
            }
            // The use case ends a cancelled segment without an error. When it is not ours (a stray
            // CancellationError from below while this task is still active), the segment stopped
            // short with nothing to say: a failure. Ending with no error would re-plan the same
            // paragraph forever.
            if error == nil, !Task.isCancelled, answered.count < expected {
                error = .transientError(Self.TRANSLATION_FAILED)
            }
            // Our own cancel: the seq has already moved on, so this is ignored.
            await self?.send(.segmentDone(seq: mySeq, error: error))
        }
    }

    private func cancelRunning() {
        running?.cancel()
        running = nil
        current = nil
        seq += 1 // a done from the cancelled segment must not end the next one
    }

    private func discardTranslations() {
        epoch += 1
        results = [:]
        translated = [:]
        snapshot = [:]
        notes = [:]
        readyAt = [:]
        fill = nil
        foregroundError = nil
        foregroundErrorPersistent = false
        backgroundPaused = false
        banner = .idle
        notice = nil
        publish()
    }

    private func gateOpen() -> Bool { !provider.requiresNetwork || paneVisible }

    private func isTranslated(_ chapter: Int, _ para: Int) -> Bool { translated[chapter]?.contains(para) == true }

    private func isChapterDone(_ chapter: Int) -> Bool {
        guard let book, book.chapters.indices.contains(chapter) else { return true }
        return (translated[chapter]?.count ?? 0) >= book.chapters[chapter].paragraphs.count
    }

    private func progressOf(_ work: Work) -> Int {
        switch work.kind {
        case .fill:
            let chapter = work.segment.chapterIndex
            let size = book.flatMap { $0.chapters.indices.contains(chapter) ? $0.chapters[chapter].paragraphs.count : nil } ?? 0
            return size == 0 ? 0 : min(max((translated[chapter]?.count ?? 0) * 100 / size, 0), 100)
        case .visible, .background:
            let total = max(work.segment.endInclusive - work.segment.start + 1, 1)
            return min(max(doneInSegment * 100 / total, 0), 100)
        }
    }

    private func setBanner(_ state: TranslationState) {
        if banner == state { return }
        banner = state
        publish()
    }

    private func publish() {
        output.send(TranslationUpdate(translations: snapshot, state: banner, notice: notice, notes: notes))
    }

    // MARK: - For tests

    /// Whether a segment is running.
    var isRunning: Bool { running != nil }

    /// Returns once no segment runs (Kotlin's tests drain the loop with `runCurrent()`): every event
    /// has been handled and nothing more starts by itself. A cancelled caller (a test's time limit)
    /// stops waiting.
    func whenIdle() async {
        await withTaskCancellationHandler {
            if running == nil || isShutDown || Task.isCancelled { return }
            await withCheckedContinuation { idleWaiters.append($0) }
        } onCancel: {
            Task { await self.resumeIdleWaiters() }
        }
    }

    private func resumeIdleWaiters() {
        let waiters = idleWaiters
        idleWaiters = []
        waiters.forEach { $0.resume() }
    }
}

/// The engine's snapshots for any number of consumers (Kotlin's `StateFlow`): each new consumer gets
/// the current value first, then the newest one whenever it asks (a slow consumer skips the
/// intermediate ones, never the last). An equal value is not sent again. A consumer that stops is
/// dropped; `finish` ends every stream, and later ones end after their first value.
final class TranslationUpdates: @unchecked Sendable {
    private let lock = NSLock()
    private var value: TranslationUpdate
    private var consumers: [UUID: AsyncStream<TranslationUpdate>.Continuation] = [:]
    private var finished = false

    init(_ initial: TranslationUpdate) { value = initial }

    var consumerCount: Int { lock.withLock { consumers.count } }

    func subscribe() -> AsyncStream<TranslationUpdate> {
        let (stream, continuation) = AsyncStream.makeStream(of: TranslationUpdate.self, bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        continuation.onTermination = { [weak self] _ in
            guard let self else { return }
            _ = self.lock.withLock { self.consumers.removeValue(forKey: id) }
        }
        let keep = lock.withLock { () -> Bool in
            continuation.yield(value)
            if finished { return false }
            consumers[id] = continuation
            return true
        }
        if !keep { continuation.finish() }
        return stream
    }

    /// Yields after unlocking: a consumer cancelled meanwhile runs its termination (which takes the
    /// lock) while holding its task's status lock, and a yield to that consumer needs the same status
    /// lock — under the lock the two would wait for each other. Sends come from the engine actor, one
    /// at a time, so the order holds. No consumer gets a value twice: the value is stored and the
    /// consumers are taken in one locked step, so one that subscribes later gets the new value from
    /// `subscribe` and is not among those this send yields to.
    func send(_ update: TranslationUpdate) {
        let targets = lock.withLock { () -> [AsyncStream<TranslationUpdate>.Continuation] in
            guard !finished, update != value else { return [] }
            value = update
            return Array(consumers.values)
        }
        for continuation in targets { continuation.yield(update) }
    }

    func finish() {
        let all = lock.withLock { () -> [AsyncStream<TranslationUpdate>.Continuation] in
            finished = true
            defer { consumers = [:] }
            return Array(consumers.values)
        }
        all.forEach { $0.finish() }
    }
}

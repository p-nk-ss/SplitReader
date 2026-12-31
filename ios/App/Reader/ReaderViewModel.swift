import Foundation
import MirrolitCore
import Observation
import UIKit

/// The reader's state and actions for one book: a port of the reading-only part of
/// `ReaderViewModel.kt` (`loadBook`, `handleBookLoaded`, `onReadingPositionChanged`, `markFinished`,
/// `selectChapter`, `consumePendingJump`, `updateAppearance`; notes (vm) §2).
///
/// The appearance has one writer in the app, `LiveAppearance`: this view model reads it there and
/// changes it only through `LiveAppearance.update`. It follows that value, so a change made in
/// Settings (or by any other holder of the preferences) reaches an open reader; when
/// "Show illustrations" changes, the rows are rebuilt and the list re-anchors on the paragraph being
/// read, offset kept, through the one jump path.
///
/// It owns the bars (`ReaderBars`, timed by the injected clock) and their reactions: a tap on the
/// list closes a shown selection or else toggles them (`tapped`); the bubble pauses them; a
/// persistent failure or System's needs-download card holds them. Both reactions are heard synchronously from the translation model
/// (every write of its `selection` and `banner`), never through an observation that may coalesce,
/// and the state present when the book is shown (`shown`) counts at once. VoiceOver hears the
/// bubble and the banner through the injected announcer, once per change, in order, from the
/// moment the book is shown.
///
/// It owns the one sheet over the reader (`sheet`): one opening clears the selection, then pauses
/// the bars, and Bookmarks then makes the list report its place (`flushPlace`); every sheet closed
/// starts the bars' full delay again. iOS's own download sheet clears the selection without pausing
/// the bars, and Display's "Word highlight on tap" turned off clears it too.
///
/// It drives the reading sessions and hears the app's activity from one injected source
/// (`AppActivity`, delivered synchronously). While the book is shown (`shown` … `hidden`)
/// will-resign-active and did-enter-background make the list report its place (`flushPlace`: a call,
/// so what follows it reads the place on top; becoming active does not); entering the background then
/// tells the translation (`backgrounded`) and ends the session; becoming active tells the
/// translation (`foregrounded`) and starts the next session. Entering the background and
/// terminating reach the sessions for the view model's whole life, so a write started at `hidden`
/// is still awaited when the app is terminated.
@MainActor
@Observable
final class ReaderViewModel {
    enum State {
        case loading
        case failed(String)
        case ready(ReaderContent)
    }

    /// `R.string.error_file_access`: the owned copy of the book is gone.
    static let fileAccessMessage = "Can't access this file — reopen it via \"Open book\"."

    private(set) var state: State = .loading
    /// The paragraph at the top of the list, as last reported (or the target of the last jump).
    private(set) var position = ReadingPosition.START
    /// A jump for the list to make once (restore, chapter picker, bookmark, illustrations toggle).
    private(set) var pendingJump: ReaderJump?
    /// The saved place is the book's start: the list starts at the top with no jump.
    private(set) var startsAtTop = false
    /// The list is in the end-of-book state: the footer shows 100 %.
    private(set) var bookEndVisible = false

    /// The book's translation (nil only in tests that build no composition): the view model owns it,
    /// forwards to it and closes it when the reader leaves; it keeps no translation state of its own.
    /// One model for the view model's life: a reader shown again after it was closed (a tab switch
    /// under it) opens the same model again (`shown`; or `load`, when it was closed before the load
    /// began).
    let translation: ReaderTranslationModel?
    /// The book's bookmarks (nil only in tests that give none): their state and writes live there;
    /// the view model only jumps to one (`jumpToBookmark`).
    @ObservationIgnored let bookmarks: ReaderBookmarks?
    /// The bubble's Save (nil only in tests that give none): its state and write live there.
    @ObservationIgnored let wordSaver: ReaderWordSaver?
    /// The bubble's Listen (nil only in tests that give none): the speech lives there.
    @ObservationIgnored let speech: ReaderSpeech?
    /// The book's reading sessions (nil only in tests that give none): the view model drives them
    /// (`shown`, `hidden`, the app's activity).
    @ObservationIgnored let sessions: ReaderSessionTracker?
    /// The app's activity (the app's one `UIKitAppActivity`).
    @ObservationIgnored let appActivity: any AppActivity

    /// "Word highlight on tap" when the reader opens: on.
    nonisolated static let wordHighlightAtEntry = true

    /// The one sheet over the reader, nil when none shows (SwiftUI's drag-dismiss writes nil). Every
    /// write applies the rules at once: nil → a sheet clears the selection, then pauses the bars
    /// (`.bookmarks` also flushes the list's place); a sheet → another changes neither again; → nil starts
    /// the bars' full delay. A new case needs no rule of its own.
    var sheet: ReaderSheet? {
        didSet { sheetChanged(from: oldValue, to: sheet) }
    }

    /// Display's "Word highlight on tap": on at each reader entry, never stored (Kotlin
    /// `remember { true }`). Turned off it closes an open selection (the list stops taking long
    /// presses through `wordHighlightEnabled`).
    var wordHighlight = ReaderViewModel.wordHighlightAtEntry {
        didSet {
            if oldValue, !wordHighlight { translation?.clearSelection() }
        }
    }

    /// The way to the list that shows the book (`ReaderList` attaches it): `flushPlace` calls it.
    @ObservationIgnored let listFlush = ReaderListFlush()

    /// The paragraph on top is bookmarked (the top bar's button, the Bookmarks sheet's toggle).
    var isCurrentBookmarked: Bool { bookmarks?.isBookmarked(position) ?? false }

    /// The reader's bars are shown (`ReaderBars`).
    var barsVisible: Bool { bars.visible }

    /// The bubble for the model's selection, nil while none is shown.
    var bubble: WordBubbleContent? {
        guard let translation, let selection = translation.selection else { return nil }
        return WordBubbleContent.make(
            selection, source: translation.source, target: translation.target, canSave: saveRequest != nil)
    }

    /// What Save would store now: nil unless the selection is a WORD with a `.ready` translation.
    var saveRequest: SaveWordRequest? {
        guard case .ready(let content) = state else { return nil }
        return translation.flatMap { wordSaver?.request(from: $0, book: content.book) }
    }

    /// The model's selection as the list draws it.
    var listSelection: ListSelection? { Self.listSelection(translation?.selection) }

    /// A selection as the list draws it: its paragraph and UTF-16 range.
    static func listSelection(_ s: WordSelection?) -> ListSelection? {
        s.map { ListSelection(chapter: $0.chapter, paragraph: $0.paragraph, range: $0.start..<$0.end) }
    }

    /// The reader's one notice's text (the word saver's and the speech's are the same object in
    /// the app).
    var noticeText: String? { (wordSaver?.notice ?? speech?.notice)?.text }

    /// The reading appearance now (the app's one `LiveAppearance`).
    var appearance: ReadingAppearance { live.value }

    @ObservationIgnored let uri: String
    @ObservationIgnored private let files: any BookFiles
    @ObservationIgnored private let parse: ParseBookUseCase
    @ObservationIgnored private let preferences: any ReadingPreferences
    @ObservationIgnored private let live: LiveAppearance
    @ObservationIgnored private let pictureSizes: PictureSizes
    /// Shown at open, hidden 3.5 s after the book is first shown (`shown`).
    @ObservationIgnored private let bars: ReaderBars
    /// Says a text with VoiceOver (the app: `UIAccessibility.post(.announcement)`).
    @ObservationIgnored private let announce: @MainActor (String) -> Void
    /// The bubble as last heard from the model: an announcement is the change from it.
    @ObservationIgnored private var lastBubble: WordBubbleContent?
    /// The book has been shown (`shown`): announcements are made from then on.
    @ObservationIgnored private var hasShown = false
    /// Between `shown` and `hidden`: the app's activity drives the flush, the translation and the
    /// session's start.
    @ObservationIgnored private var isShown = false
    @ObservationIgnored private var activityObservation: AppActivityObservation?
    /// A load is running or the book is shown: `load` does nothing.
    @ObservationIgnored private var loadStarted = false
    /// A `load` call is inside its body (possibly cancelled, not yet at a cancellation point):
    /// another call waits for it to end before deciding (`loadWaiters`).
    @ObservationIgnored private var loadRunning = false
    @ObservationIgnored private var loadWaiters: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored private var following: Task<Void, Never>?
    /// How many times the translation was closed: a `load` during which it closed leaves it closed.
    @ObservationIgnored private var closes = 0
    /// The reader was hidden or closed since it was last shown: the next `shown` is a return.
    @ObservationIgnored private var away = false
    /// The screen has gone (`hidden`): from then on every save calls `onLeft` again.
    @ObservationIgnored private(set) var hasLeft = false

    /// The reader's tab was left (`leave`): it loads, shows and stores nothing any more.
    @ObservationIgnored private var isGone = false

    /// Closed (`close`) and not shown since: the speech was stopped then, and the app's one synthesizer
    /// may speak for another reader by now.
    @ObservationIgnored private var isClosed = false

    /// Called when the screen leaves (`hidden`) and after every save that arrives afterwards (the
    /// list's last report may come after the screen has gone): the Library re-reads its cards.
    @ObservationIgnored var onLeft: (() -> Void)?

    init(
        uri: String, files: any BookFiles, parse: ParseBookUseCase, preferences: any ReadingPreferences,
        appearance: LiveAppearance, pictureSizes: PictureSizes,
        makeTranslation: ((_ uri: String, _ appActivity: any AppActivity) -> ReaderTranslationModel)? = nil,
        makeBookmarks: ((String) -> ReaderBookmarks)? = nil,
        makeWordSaver: ((String) -> ReaderWordSaver)? = nil,
        makeSpeech: (() -> ReaderSpeech)? = nil,
        makeSessions: ((String) -> ReaderSessionTracker)? = nil,
        appActivity: any AppActivity,
        clock: any ReaderListClock = SystemReaderListClock(),
        voiceOverRunning: @escaping @MainActor () -> Bool = { UIAccessibility.isVoiceOverRunning },
        announce: @escaping @MainActor (String) -> Void = {
            UIAccessibility.post(notification: .announcement, argument: $0)
        }
    ) {
        self.uri = uri
        self.files = files
        self.parse = parse
        self.preferences = preferences
        live = appearance
        self.pictureSizes = pictureSizes
        // The translation asks the same `AppActivity` as this view model (one source of activity).
        translation = makeTranslation?(uri, appActivity)
        bookmarks = makeBookmarks?(uri)
        wordSaver = makeWordSaver?(uri)
        speech = makeSpeech?()
        sessions = makeSessions?(uri)
        self.appActivity = appActivity
        bars = ReaderBars(clock: clock, voiceOverRunning: voiceOverRunning)
        self.announce = announce
        following = Task { [weak self, live] in
            for await value in Observations({ live.value }) {
                guard let self else { return }
                showIllustrations(value.showIllustrations)
            }
        }
        if let translation { listen(to: translation) }
        activityObservation = appActivity.observe { [weak self] in self?.activityChanged($0) }
    }

    isolated deinit {
        following?.cancel()
        // A reopen still loading closes now, not once its load ends (its task holds the model).
        translation?.close()
    }

    /// Sets `model`'s listeners (once, for the one model this view model makes: the model's own doc
    /// says so). They stay through every close and reopen.
    private func listen(to model: ReaderTranslationModel) {
        assert(
            model.onSelectionChange == nil && model.onBannerChange == nil
                && model.onSystemDownloadRequestChange == nil,
            "the translation model's listeners are set once, by ReaderViewModel")
        model.onSelectionChange = { [weak self] _, _ in self?.selectionChanged() }
        model.onBannerChange = { [weak self] old, new in self?.bannerChanged(from: old, to: new) }
        model.onSystemDownloadRequestChange = { [weak model] old, new in
            // iOS's own download sheet closes the selection; it does not pause the bars.
            if old == nil, new != nil { model?.clearSelection() }
        }
    }

    /// The chapter of the paragraph at the top (Kotlin: `currentChapterIndex = position.chapter`).
    var currentChapterIndex: Int { position.chapter }

    // MARK: - The bars

    /// The book is on screen (`ReaderReady.onAppear`; again after a tab switch under the reader):
    /// the bars' first 3.5 s begin (once: a second call without a leave between does not restart
    /// them), then the reading session starts unless the app is in the background (then at the next
    /// became-active); in the background the translation is told so too. The bubble and the banner present now count at once without being applied
    /// here: the listeners have kept the bars' pause and hold since the model was made. Shown again
    /// after `hidden` or `close` (a tab switch: both run, and the list is kept) is a return: the bars
    /// show with the full delay, the screen counts as not left, and a closed translation opens again
    /// (`reopenTranslation`).
    func shown() {
        guard !isGone else { return }
        hasShown = true
        bars.start()
        guard case .ready(let content) = state else { return }
        isShown = true
        isClosed = false
        if away {
            // A return (a tab switch under the reader): as at a first show.
            away = false
            hasLeft = false
            bars.reshow()
        }
        reopenTranslation(content.book)
        // Shown while the app is in the background (a first show, a show after `load()` opened the
        // closed translation, or a return that reopens it): the translation hears it now, as the
        // session tracker does below (spec D6, 2026-12-25), and the return at the next became-active.
        // Inactive (Control Centre over the reader) likewise: System's languages are not asked about.
        if let translation, !translation.isClosed {
            switch appActivity.phase {
            case .background: translation.backgrounded()
            case .inactive: translation.resignedActive()
            case .active: break
            }
        }
        // The tracker keeps these closures until `hidden`, so they hold the view model weakly.
        sessions?.bookShown(
            content.book, appActive: appActivity.phase != .background,
            position: { [weak self] in self?.position ?? .START },
            language: { [weak self] in
                let translation = self?.translation
                return ReadingSession.languageCode(
                    translatable: translation?.translatable ?? false, source: translation?.source,
                    detection: translation?.detection ?? .unknown)
            })
    }

    /// The book's screen has gone (`ReaderReady.onDisappear`; also a tab switch under the reader,
    /// which may show it again): the list reports its place, the session ends, then the reader
    /// leaves — the translation closes (a return reopens it) and `onLeft` runs, now and again after
    /// each later save, so the order of the list's last report and the screen's going does not
    /// matter.
    func hidden() {
        guard !isGone else { return }
        isShown = false
        away = true
        flushPlace()  // before the session ends: it stores how far the reader came
        sessions?.bookHidden()
        hasLeft = true
        closeTranslation()
        onLeft?()
    }

    /// The list's visible range: to the translation (which keeps it across a close).
    func visibleRange(_ start: ReadingPosition, _ end: ReadingPosition) {
        translation?.visibleRange(start, end)
    }

    private func closeTranslation() {
        closes += 1
        translation?.close()
    }

    /// Shown again after the translation was closed (a tab switch under the reader closes it: SwiftUI
    /// gives no sign that it is not a leave): the same model opens again for the same book (its
    /// language, the chosen source, the target and the translator come back from the preferences and
    /// the settings, the translations from the cache), from the model's own place. The reopen begins
    /// in this turn (`Task.immediate` runs `bookLoaded` up to its first suspension), so what the view
    /// sends next — a word, a download, a language, a jump — reaches an open model. A return while
    /// the app is in the background tells it so right after, in `shown()` (R7: heard at the next
    /// became-active), before its engine opens. Nothing while it is open or reopening.
    private func reopenTranslation(_ book: Book) {
        guard let translation, translation.isClosed else { return }
        let place = position
        Task.immediate { await translation.bookLoaded(book, at: place) }
    }

    /// The reader closes (`ReaderScreen.onDisappear`, from any state, and before `ReaderScreen` makes
    /// the view model of another book): the translation closes (a reopen still loading too; a return
    /// opens it again), then the speech stops. Legal in any state and any number of times (a
    /// closed translation stays closed; a stop with nothing spoken does nothing). It calls no
    /// `onLeft`: leaving while the book loads or from its failure changed nothing, and the shown
    /// book's `hidden` has its own.
    func close() {
        guard !isGone else { return }
        away = true
        isClosed = true
        closeTranslation()
        speech?.stop()
    }

    /// The reader's tab was left (`SelectedTab`), and the reader leaves with it for good: when this
    /// returns the list has reported its place, the session has ended and `onLeft` has run (the shown
    /// book's, as `hidden`), the translation is closed, the speech stopped (unless `close` had stopped it
    /// already) and the sheet over the reader closed. From then on nothing here writes the book's data or
    /// runs: SwiftUI's disappearances and the list's last reports arrive some hundreds of milliseconds
    /// later, when the same book may already be read on in another reader, or deleted. Legal in any
    /// state; a second call does nothing.
    func leave() {
        guard !isGone else { return }
        if isShown { hidden() }
        // Closed already: only the translation, which a load that ended since may have opened.
        if isClosed { closeTranslation() } else { close() }
        sheet = nil
        isGone = true
    }

    /// While the book's screen is shown (`ReaderReady.task`): follows the book's bookmarks, so the top
    /// bar's button is right before the sheet first opens. Returns when its task is cancelled.
    func whileShown() async {
        await bookmarks?.follow()
    }

    /// The app's activity. While shown: will-resign-active and did-enter-background flush and tell the
    /// translation; the background then ends the session; active tells the translation,
    /// then starts the session.
    /// The background and termination reach the sessions whether shown or not.
    private func activityChanged(_ event: AppActivityEvent) {
        switch event {
        case .resignedActive:
            guard isShown else { return }
            flushPlace()
            translation?.resignedActive()
        case .enteredBackground:
            if isShown {
                flushPlace()
                translation?.backgrounded()
            }
            sessions?.appActiveChanged(false)
        case .becameActive:
            guard isShown else { return }
            translation?.foregrounded()
            sessions?.appActiveChanged(true)
        case .terminating:
            sessions?.appTerminating()
        }
    }

    /// A tap on the list: closes a shown selection, otherwise toggles the bars; never both.
    func tapped() {
        if let translation, translation.selection != nil {
            translation.clearSelection()
        } else {
            bars.toggle()
        }
    }

    /// A control shows the hidden bars (a compact pill), with the full delay.
    func showBars() {
        bars.show()
    }

    // MARK: - Sheets and the selection

    /// Opens `sheet` over the reader (the top bar's buttons, the banners' Switch translator and
    /// language chip).
    func open(_ sheet: ReaderSheet) {
        self.sheet = sheet
    }

    /// The bubble's Listen: speaks the selection (it stays open).
    func listen() {
        if let translation { speech?.listen(from: translation) }
    }

    /// The bubble's Save: stores the selection's `.ready` text (it stays open).
    func save() {
        wordSaver?.save(saveRequest)
    }

    /// The bubble's Retry.
    func retrySelection() {
        translation?.retrySelection()
    }

    /// The bubble's Close (×).
    func closeSelection() {
        translation?.clearSelection()
    }

    private func sheetChanged(from old: ReaderSheet?, to new: ReaderSheet?) {
        guard old != new else { return }
        switch (old, new) {
        case (nil, .some):
            translation?.clearSelection()
            bars.sheetChanged(open: true)
        case (.some, nil):
            bars.sheetChanged(open: false)
        default:
            break  // one sheet replaced by another: the selection is gone, the bars stay paused
        }
        // The button and the sheet's toggle read `position`, which the list reports 300 ms after it
        // last moved: opening Bookmarks reports the place it shows now, before the sheet is built.
        if new == .bookmarks { flushPlace() }
    }

    /// The list reports the place on top now (`onReadingPositionChanged`, within this call), unless it
    /// is the one last reported. Nothing while a jump waits for the list: `position` is already the
    /// jump's target, and the list still shows the place being left.
    private func flushPlace() {
        guard pendingJump == nil else { return }
        listFlush.flush()
    }

    /// The model's selection was written: the bubble's pause, then its announcement.
    private func selectionChanged() {
        let bubble = bubble
        bars.bubbleChanged(shown: bubble != nil)
        // With VoiceOver: the bubble when it appears, its body when it becomes an answer.
        if hasShown, let text = WordBubbleContent.announcement(from: lastBubble, to: bubble) { announce(text) }
        lastBubble = bubble
    }

    /// The model's banner was written: the bars' hold, then its announcement.
    private func bannerChanged(from old: ReaderTranslationModel.Banner, to new: ReaderTranslationModel.Banner) {
        bars.bannerChanged(new)
        // With VoiceOver a new failure or needs-download banner is said once (a failure hidden after
        // the background never becomes `.failed`).
        if hasShown, let text = TranslationBannerText.announcement(from: old, to: new) { announce(text) }
    }

    /// After a save: the Library hears of it if the screen has already gone.
    private func savedAfterLeaving() {
        if hasLeft { onLeft?() }
    }

    /// The footer's progress: 1 in the end-of-book state, else `Book.progressAt(position)`.
    var progress: Float {
        if bookEndVisible { return 1 }
        guard case .ready(let content) = state else { return 0 }
        return content.book.progressAt(position)
    }

    /// Opens the book: once (a repeat call for a book loaded or loading does nothing); a failed load
    /// can be retried. A cancelled parse changes nothing. A call made while another is still inside
    /// its body waits for it first: a fast tab flip during the load cancels the first call's task
    /// and starts the return's before the first has reached a cancellation point; deciding at once
    /// would leave the return with nothing to do and the cancelled load with the spinner for good. A
    /// waiter whose own task was cancelled meanwhile returns without loading. A reader whose tab was left
    /// (`leave`) loads nothing.
    func load() async {
        var waited = false
        while loadRunning {
            waited = true
            await withCheckedContinuation { loadWaiters.append($0) }
        }
        if waited, Task.isCancelled { return }
        guard !loadStarted, !isGone else { return }
        loadStarted = true
        loadRunning = true
        defer {
            loadRunning = false
            let waiters = loadWaiters
            loadWaiters = []
            waiters.forEach { $0.resume() }
        }
        // A translation closed before this call began (a tab switch during an earlier, cancelled load)
        // opens again with the book; a close() arriving during this load leaves it closed.
        let closesAtStart = closes
        state = .loading
        guard let file = await files.bookFile(for: uri) else {
            fail(Self.fileAccessMessage)
            return
        }
        let result: ParseResult
        do {
            result = try await parse(BookSource(file: file, fileName: file.lastPathComponent, key: uri))
        } catch {
            loadStarted = false  // cancelled: the screen has gone; a later open loads again
            return
        }
        switch result {
        case .error(let message):
            fail(message)
        case .success(let book):
            let content = await ReaderContent.make(
                book: book, showIllustrations: appearance.showIllustrations, sizes: pictureSizes)
            if Task.isCancelled {
                loadStarted = false
                return
            }
            let saved = preferences.getReadingPosition(uri).coercedTo(content.book)
            // The language is known before the list first shows: no one-column flash, no re-layout. A
            // translation closed by a tab switch during an earlier load opens again here (then `shown`
            // reopens nothing), so the language is known on this path too.
            if closes == closesAtStart { await translation?.bookLoaded(content.book, at: saved) }
            if Task.isCancelled {
                // The screen went while the language was detected: the engine must not run on.
                closeTranslation()
                loadStarted = false
                return
            }
            position = saved
            if content.book.isAtStart(saved) {
                startsAtTop = true
            } else {
                pendingJump = ReaderJump(position: saved)
            }
            // "Show illustrations" may have changed while the pictures were read.
            let show = appearance.showIllustrations
            state = .ready(content.showIllustrations == show ? content : content.with(showIllustrations: show))
        }
    }

    private func fail(_ message: String) {
        loadStarted = false
        state = .failed(message)
    }

    /// The list's top paragraph changed: saved with the progress, and the excerpt for the Library's
    /// "Continue reading" card (none at the very start: nothing has been read).
    func onReadingPositionChanged(_ position: ReadingPosition) {
        guard !isGone, case .ready(let content) = state else { return }
        let book = content.book
        self.position = position
        preferences.saveReadingPosition(uri, position)
        preferences.saveProgress(uri, book.progressAt(position))
        if !book.isAtStart(position) {
            let paragraph = book.chapters[safe: position.chapter]?.paragraphs[safe: position.paragraph]
            if let excerpt = SynopsisExtractor.normalize(paragraph) {
                preferences.saveExcerpt(uri, excerpt)
            }
        }
        savedAfterLeaving()
    }

    /// The list entered (`true`) or left the end-of-book state. Entering it marks the book finished;
    /// leaving it never clears that.
    func bookEndChanged(_ atEnd: Bool) {
        guard !isGone, atEnd != bookEndVisible else { return }
        bookEndVisible = atEnd
        if atEnd {
            preferences.markFinished(uri)
            savedAfterLeaving()
        }
    }

    /// Jumps to chapter `index`'s masthead; out of range: ignored. Nothing is saved until the list
    /// reports where it landed.
    func selectChapter(_ index: Int) {
        guard case .ready(let content) = state, content.book.chapters.indices.contains(index) else { return }
        let target = ReadingPosition(chapter: index, paragraph: 0, offset: 0)
        position = target
        pendingJump = ReaderJump(position: target, atChapterStart: true)
        // Seeds the translation there; the list's report widens it once the chapter is laid out.
        translation?.jumped(to: target)
    }

    /// Jumps to a bookmarked paragraph, at its start, through the one jump path
    /// (ReaderViewModel.kt:503-510). A chapter outside the book is ignored; a paragraph outside its
    /// chapter lands on the nearest one. Nothing is saved until the list reports where it landed.
    func jumpToBookmark(chapter: Int, paragraph: Int) {
        guard case .ready(let content) = state, content.book.chapters.indices.contains(chapter) else { return }
        let target = ReadingPosition(chapter: chapter, paragraph: paragraph, offset: 0).coercedTo(content.book)
        position = target
        pendingJump = ReaderJump(position: target)
        translation?.jumped(to: target)
    }

    func consumePendingJump() {
        pendingJump = nil
    }

    /// Changes the appearance through `LiveAppearance`. A change of "Show illustrations" (before and
    /// after this update) rebuilds the rows and re-anchors on the paragraph being read. A text-size
    /// or any other change makes no jump: the list keeps its own place.
    func updateAppearance(_ transform: @Sendable (ReadingAppearance) -> ReadingAppearance) {
        let before = live.value
        live.update(transform)
        let after = live.value
        if after.showIllustrations != before.showIllustrations {
            showIllustrations(after.showIllustrations)
        }
    }

    /// Makes the rows show or hide pictures as `show` says, if they do not yet, and jumps back to
    /// the paragraph being read with its offset (Kotlin: the offset is kept; a paragraph's own
    /// layout does not depend on pictures).
    private func showIllustrations(_ show: Bool) {
        guard case .ready(let content) = state, content.showIllustrations != show else { return }
        state = .ready(content.with(showIllustrations: show))
        pendingJump = ReaderJump(position: position)
    }
}

extension Array {
    /// The element at `index`, or nil outside the array (Kotlin: `getOrNull`).
    fileprivate subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

/// A sheet over the reader. `ReaderViewModel.sheet` holds at most one; the view presents it with one
/// `.sheet(item:)`.
enum ReaderSheet: Identifiable, Hashable, CaseIterable {
    case display
    case chapters
    case bookmarks
    /// The translator picker (and the key sheet over it).
    case translator
    /// The language picker, open on this tab.
    case languages(LanguagePickerTab)

    var id: Self { self }

    /// Every sheet (the module's tests run each rule over all of them): a new case joins here; a
    /// new language tab joins by itself.
    static let allCases: [ReaderSheet] =
        [.display, .chapters, .bookmarks, .translator] + LanguagePickerTab.allCases.map { .languages($0) }
}

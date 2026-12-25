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
/// the bars (Bookmarks also makes the list report its place now, `flushToken`); every sheet closed
/// starts the bars' full delay again. iOS's own download sheet clears the selection without pausing
/// the bars, and Display's "Word highlight on tap" turned off clears it too.
///
/// It drives the reading sessions and hears the app's activity from one injected source
/// (`AppActivity`, delivered synchronously). While the book is shown (`shown` … `hidden`)
/// will-resign-active and did-enter-background make the list report its place (`flushToken`;
/// becoming active does not); entering the background then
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
    /// A reader shown again after it was closed (a tab switch under it) gets a fresh one, made by the
    /// same factory for the same book (`shown`; or `load`, when it was closed while the book loaded);
    /// the closed one is let go.
    private(set) var translation: ReaderTranslationModel?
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
    /// (`.bookmarks` also bumps `flushToken`); a sheet → another changes neither again; → nil starts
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

    /// A command to the list: each change makes it report its place at once (the list's interface
    /// keeps it a command-as-state).
    private(set) var flushToken = 0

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
    /// Makes the book's translation (at init, and again when a closed one is reopened).
    @ObservationIgnored private let makeTranslation: ((String) -> ReaderTranslationModel)?
    /// A fresh translation loading the book after a return (`shown`); it becomes `translation` once
    /// loaded, so the closed one's text stays on screen meanwhile. Closed with the reader.
    @ObservationIgnored private var reopening: (model: ReaderTranslationModel, task: Task<Void, Never>)?
    #if DEBUG
    /// For tests: the last reopen's work (it ends once the fresh translation has loaded the book, or
    /// was closed meanwhile).
    @ObservationIgnored private(set) var lastReopen: Task<Void, Never>?
    #endif
    /// The range the list reported last: a reopened translation starts from it.
    @ObservationIgnored private var lastVisibleRange: (start: ReadingPosition, end: ReadingPosition)?
    /// The reader was hidden or closed since it was last shown: the next `shown` is a return.
    @ObservationIgnored private var away = false
    /// The screen has gone (`hidden`): from then on every save calls `onLeft` again.
    @ObservationIgnored private(set) var hasLeft = false

    /// Called when the screen leaves (`hidden`) and after every save that arrives afterwards (the
    /// list's last report may come after the screen has gone): the Library re-reads its cards.
    @ObservationIgnored var onLeft: (() -> Void)?

    init(
        uri: String, files: any BookFiles, parse: ParseBookUseCase, preferences: any ReadingPreferences,
        appearance: LiveAppearance, pictureSizes: PictureSizes,
        makeTranslation: ((String) -> ReaderTranslationModel)? = nil,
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
        self.makeTranslation = makeTranslation
        translation = makeTranslation?(uri)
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
        // A fresh translation still loading closes now, not once its load ends (its task holds it).
        reopening?.task.cancel()
        reopening?.model.close()
    }

    /// Sets `model`'s listeners (once per model, made by this view model: the model's own doc says
    /// so). A fresh model is heard from the moment it is made (`reopenTranslation`): what it writes
    /// while it loads is the reader's next state (the closed one shows no banner and no selection).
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
    /// became-active). The bubble and the banner present now count at once without being applied
    /// here: the listeners have kept the bars' pause and hold since the model was made. Shown again
    /// after `hidden` or `close` (a tab switch: both run, and the list is kept) is a return: the bars
    /// show with the full delay, the screen counts as not left, and a closed translation is reopened
    /// (`reopenTranslation`).
    func shown() {
        hasShown = true
        bars.start()
        guard case .ready(let content) = state else { return }
        isShown = true
        if away {
            // A return (a tab switch under the reader): as at a first show.
            away = false
            hasLeft = false
            bars.reshow()
        }
        reopenTranslation(content.book)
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
        isShown = false
        away = true
        flushToken += 1
        sessions?.bookHidden()
        hasLeft = true
        closeTranslation()
        onLeft?()
    }

    /// The list's visible range: to the translation, and kept for a reopened one.
    func visibleRange(_ start: ReadingPosition, _ end: ReadingPosition) {
        lastVisibleRange = (start, end)
        translation?.visibleRange(start, end)
    }

    /// Closes the shown translation and a fresh one still loading.
    private func closeTranslation() {
        translation?.close()
        reopening?.task.cancel()
        reopening?.model.close()
        reopening = nil
    }

    /// Shown again after the translation was closed (a tab switch under the reader closes it: SwiftUI
    /// gives no sign that it is not a leave): a fresh translation from the same factory loads the same
    /// book (its language, the chosen source, the target and the translator come back from the
    /// preferences and the settings, the translations from the cache), starting from the place and
    /// the range shown now; it replaces the closed one once loaded. Nothing while one is loading.
    private func reopenTranslation(_ book: Book) {
        guard let makeTranslation, let closed = translation, closed.isClosed, reopening == nil else { return }
        let fresh = makeTranslation(uri)
        listen(to: fresh)
        // R7: a return while the app is in the background is heard at the next became-active.
        if appActivity.phase == .background { fresh.backgrounded() }
        let place = position
        let task = Task { [weak self, fresh] in
            // Closed before this task ran: `bookLoaded` would open it again.
            guard !fresh.isClosed else { return }
            await fresh.bookLoaded(book, at: place)
            self?.reopened(fresh)
        }
        reopening = (fresh, task)
        #if DEBUG
        lastReopen = task
        #endif
    }

    /// Before the book loads: a translation closed by a tab switch during an earlier load is
    /// replaced at once by a fresh one from the same factory, which the load then gives the book.
    private func replaceClosedTranslation() {
        guard let makeTranslation, let closed = translation, closed.isClosed else { return }
        let fresh = makeTranslation(uri)
        // Like the model made at init: it hears no app activity before the book is shown.
        listen(to: fresh)
        translation = fresh
    }

    /// The fresh translation has loaded the book: it is the shown one from now on, starting from the
    /// range the list shows. Nothing when it was closed meanwhile (`closeTranslation` dropped it).
    private func reopened(_ fresh: ReaderTranslationModel) {
        guard reopening?.model === fresh else { return }
        reopening = nil
        translation = fresh
        if let range = lastVisibleRange { fresh.visibleRange(range.start, range.end) }
    }

    /// The reader closes (`ReaderScreen.onDisappear`, from any state, and before `ReaderScreen` makes
    /// the view model of another book): the translation closes (with a fresh one still loading; a
    /// return reopens it), then the speech stops. Legal in any state and any number of times (a
    /// closed translation stays closed; a stop with nothing spoken does nothing). It calls no
    /// `onLeft`: leaving while the book loads or from its failure changed nothing, and the shown
    /// book's `hidden` has its own.
    func close() {
        away = true
        closeTranslation()
        speech?.stop()
    }

    /// While the book's screen is shown (`ReaderReady.task`): follows the book's bookmarks, so the top
    /// bar's button is right before the sheet first opens. Returns when its task is cancelled.
    func whileShown() async {
        await bookmarks?.follow()
    }

    /// The app's activity. While shown: will-resign-active and did-enter-background flush; the
    /// background also tells the translation, then ends the session; active tells the translation,
    /// then starts the session.
    /// The background and termination reach the sessions whether shown or not.
    private func activityChanged(_ event: AppActivityEvent) {
        switch event {
        case .resignedActive:
            if isShown { flushToken += 1 }
        case .enteredBackground:
            if isShown {
                flushToken += 1
                (reopening?.model ?? translation)?.backgrounded()
            }
            sessions?.appActiveChanged(false)
        case .becameActive:
            guard isShown else { return }
            (reopening?.model ?? translation)?.foregrounded()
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
        // last moved: opening Bookmarks reports the place it shows now (as leaving does).
        if new == .bookmarks { flushToken += 1 }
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
    /// would leave the return with nothing to do and the cancelled load with the spinner for good.
    func load() async {
        while loadRunning {
            await withCheckedContinuation { loadWaiters.append($0) }
        }
        guard !loadStarted else { return }
        loadStarted = true
        loadRunning = true
        defer {
            loadRunning = false
            let waiters = loadWaiters
            loadWaiters = []
            waiters.forEach { $0.resume() }
        }
        // Only a translation already closed when this call began is replaced (a tab switch during
        // an earlier, cancelled load): a close() arriving during this load still ends it closed.
        let closedAtStart = translation?.isClosed == true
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
            // A tab switch during an earlier load closed the translation: the book gets a fresh one
            // here (then `shown` reopens nothing), so the language is known on this path too.
            if closedAtStart { replaceClosedTranslation() }
            // The language is known before the list first shows: no one-column flash, no re-layout.
            // A translation closed during this load stays closed (`bookLoaded` would open it again).
            if translation?.isClosed == false { await translation?.bookLoaded(content.book, at: saved) }
            if Task.isCancelled {
                // The screen went while the language was detected: the engine must not run on.
                translation?.close()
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
        guard case .ready(let content) = state else { return }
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
        guard atEnd != bookEndVisible else { return }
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

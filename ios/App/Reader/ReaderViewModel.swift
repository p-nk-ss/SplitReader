import Foundation
import MirrolitCore
import Observation

/// The reader's state and actions for one book: a port of the reading-only part of
/// `ReaderViewModel.kt` (`loadBook`, `handleBookLoaded`, `onReadingPositionChanged`, `markFinished`,
/// `selectChapter`, `consumePendingJump`, `updateAppearance`; notes (vm) §2).
///
/// The appearance has one writer in the app, `LiveAppearance`: this view model reads it there and
/// changes it only through `LiveAppearance.update`. It follows that value, so a change made in
/// Settings (or by any other holder of the preferences) reaches an open reader; when
/// "Show illustrations" changes, the rows are rebuilt and the list re-anchors on the paragraph being
/// read, offset kept, through the one jump path.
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
    @ObservationIgnored let translation: ReaderTranslationModel?
    /// The book's bookmarks (nil only in tests that give none): their state and writes live there;
    /// the view model only jumps to one (`jumpToBookmark`).
    @ObservationIgnored let bookmarks: ReaderBookmarks?
    /// The bubble's Save (nil only in tests that give none): its state and write live there.
    @ObservationIgnored let wordSaver: ReaderWordSaver?
    /// The bubble's Listen (nil only in tests that give none): the speech lives there.
    @ObservationIgnored let speech: ReaderSpeech?
    /// The book's reading sessions (nil only in tests that give none): `ReaderReady` drives it; the view
    /// model only holds it.
    @ObservationIgnored let sessions: ReaderSessionTracker?

    /// The reading appearance now (the app's one `LiveAppearance`).
    var appearance: ReadingAppearance { live.value }

    @ObservationIgnored let uri: String
    @ObservationIgnored private let files: any BookFiles
    @ObservationIgnored private let parse: ParseBookUseCase
    @ObservationIgnored private let preferences: any ReadingPreferences
    @ObservationIgnored private let live: LiveAppearance
    @ObservationIgnored private let pictureSizes: PictureSizes
    /// A load is running or the book is shown: `load` does nothing.
    @ObservationIgnored private var loadStarted = false
    @ObservationIgnored private var following: Task<Void, Never>?
    /// The screen has gone (`didLeave`): from then on every save calls `onLeft` again.
    @ObservationIgnored private(set) var hasLeft = false

    /// Called when the screen leaves (`didLeave`) and after every save that arrives afterwards (the
    /// list's last report may come after the screen has gone): the Library re-reads its cards.
    @ObservationIgnored var onLeft: (() -> Void)?

    init(
        uri: String, files: any BookFiles, parse: ParseBookUseCase, preferences: any ReadingPreferences,
        appearance: LiveAppearance, pictureSizes: PictureSizes,
        makeTranslation: ((String) -> ReaderTranslationModel)? = nil,
        makeBookmarks: ((String) -> ReaderBookmarks)? = nil,
        makeWordSaver: ((String) -> ReaderWordSaver)? = nil,
        makeSpeech: (() -> ReaderSpeech)? = nil,
        makeSessions: ((String) -> ReaderSessionTracker)? = nil
    ) {
        self.uri = uri
        self.files = files
        self.parse = parse
        self.preferences = preferences
        live = appearance
        self.pictureSizes = pictureSizes
        translation = makeTranslation?(uri)
        bookmarks = makeBookmarks?(uri)
        wordSaver = makeWordSaver?(uri)
        speech = makeSpeech?()
        sessions = makeSessions?(uri)
        following = Task { [weak self, live] in
            for await value in Observations({ live.value }) {
                guard let self else { return }
                showIllustrations(value.showIllustrations)
            }
        }
    }

    isolated deinit { following?.cancel() }

    /// The chapter of the paragraph at the top (Kotlin: `currentChapterIndex = position.chapter`).
    var currentChapterIndex: Int { position.chapter }

    /// The reader's screen has gone. `onLeft` runs now and again after each later save, so the order
    /// of the list's last report and the screen's going does not matter.
    func didLeave() {
        hasLeft = true
        translation?.close()
        onLeft?()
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
    /// can be retried. A cancelled parse changes nothing.
    func load() async {
        guard !loadStarted else { return }
        loadStarted = true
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
            // The language is known before the list first shows: no one-column flash, no re-layout.
            await translation?.bookLoaded(content.book, at: saved)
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

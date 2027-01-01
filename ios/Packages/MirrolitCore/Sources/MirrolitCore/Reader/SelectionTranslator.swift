import Foundation

/// Translates the reader's word/sentence selection (`presentation/reader/SelectionTranslator.kt`).
/// One request per long press and one per handle release (never per drag step); an answer is
/// applied only to the selection that asked for it. Main-actor API (UI callbacks): one task and a
/// request number, no actor of its own.
///
/// A lookup never starts a download, by construction: every request (a `select` and a `dragEnd`
/// alike) asks the use case with `preparesMissingPacks: false`, which never calls `prepare`. When the
/// engine that would answer lacks its pack and `readerDownload` gave, at that request, the reader's
/// own download of the pair, the lookup mirrors that download's progress until it ends and asks once
/// more (still without preparing): the pack is then there, or the lookup fails with
/// `packMissingText`. Only the reader fetches.
///
/// A failed lookup (`.failed`) is asked again, the same way and still without preparing, on the
/// bubble's Retry (`retry`) and once when the reader's own translation of the same pair recovers
/// (`readerRecovered`, called by the reader's translation model); a second failure waits for the next
/// of either. A selection that is not looked up (`.unavailable`) has neither.
@MainActor public final class SelectionTranslator {
    /// A selection's text when its language can't be translated and the caller gave no reason.
    static let untranslatableText = "This book's language can't be translated yet — choose it in the language menu"
    /// The request ended with neither an answer nor an error, and not because this translator
    /// cancelled it.
    static let interruptedText = "Translation was interrupted — tap Retry"

    /// What the bubble says for a System pair whose languages iOS has not downloaded (an iOS state:
    /// Android has none). The download itself is the reader banner's, never the bubble's.
    static func needsDownloadText(_ provider: TranslationProvider, _ source: Language, _ target: Language) -> String {
        "\(provider.displayName) needs the \(LanguageName.english(source.code)) and "
            + "\(LanguageName.english(target.code)) languages — download them from the reader's banner"
    }

    /// What the bubble says when the engine that would answer needs a pack that is not installed
    /// and the reader is not downloading it (an iOS state: Android's lookups download). The download
    /// is the reader banner's (its Retry prepares the pack), never the bubble's. Without
    /// `fromBanner` (the reader can show no banner for the pair now: `readerShowsBanner`) the text
    /// names no banner.
    nonisolated static func packMissingText(
        _ provider: TranslationProvider, _ source: Language, _ target: Language, fromBanner: Bool = true
    ) -> String {
        "\(provider.displayName)'s \(LanguageName.english(source.code)) → \(LanguageName.english(target.code)) "
            + "language pack isn't downloaded yet" + (fromBanner ? " — download it from the banner above" : "")
    }

    private let translateText: TranslateTextUseCase

    /// Asked at each request with its source and target: the progress of the reader's own download
    /// of that pair's pack when one is running now (nil progress = unknown), ending when that
    /// download ends, however it ends; nil when none runs. Iterated only if the request finds the
    /// pack missing; it must not start anything before it is iterated. Nil closure: never.
    public var readerDownload: ((_ source: Language, _ target: Language) -> AsyncStream<Float?>?)?

    /// Asked when a request finds the pack of `source` → `target` missing: whether the reader can
    /// show a banner for that pair now (its engine translates it). False: the pack-missing text names
    /// no banner. Nil closure: it can.
    public var readerShowsBanner: ((_ source: Language, _ target: Language) -> Bool)?

    /// The selection, nil when there is none. Every change (and only a change) calls `onChange`.
    public private(set) var state: WordSelection? {
        didSet { if state != oldValue { onChange?(state) } }
    }

    public var onChange: ((WordSelection?) -> Void)?

    /// The current request's task (tests await it).
    private(set) var requestTask: Task<Void, Never>?
    private var request = 0
    /// Nil for a selection whose language can't be translated: it then says so instead of asking a
    /// translator.
    private var source: Language? = .english
    /// What a selection says when `source` is nil; nil = the generic `untranslatableText`.
    private var untranslatable: String?
    private var target: Language = .english
    private var provider: TranslationProvider = .bergamot

    public init(translateText: TranslateTextUseCase) {
        self.translateText = translateText
    }

    /// Selects `word` and translates it at once. `source`/`target`/`provider` are remembered for the
    /// next `dragEnd`; the caller must `clear` when any of them changes, so a selection never
    /// outlives what it was translated with. `type` is the caller's: a long-pressed selection is a
    /// word whatever its text.
    public func select(
        word: String, chapter: Int, paragraph: Int, start: Int, end: Int, source: Language?,
        target: Language, provider: TranslationProvider, type: SelectionType = .word,
        untranslatable: String? = nil
    ) {
        self.source = source
        self.untranslatable = untranslatable
        self.target = target
        self.provider = provider
        let selection = WordSelection(
            word: word, chapter: chapter, paragraph: paragraph, start: start, end: end, type: type,
            translation: .translating(downloadProgress: nil)
        )
        state = selection
        launch(selection)
    }

    /// A handle moved: cancels any request and shows the new range as `.pending`.
    public func dragTo(text: String, start: Int, end: Int, type: SelectionType) {
        guard var current = state else { return }
        requestTask?.cancel()
        request += 1
        current.word = text
        current.start = start
        current.end = end
        current.type = type
        current.translation = .pending
        state = current
    }

    /// The handle was released: translates the range once. Only a `.pending` selection is translated
    /// — `dragTo` is the only way into it, so a release with no drag since the last result requests
    /// nothing.
    public func dragEnd() {
        guard var current = state, current.translation == .pending else { return }
        current.translation = .translating(downloadProgress: nil)
        state = current
        launch(current)
    }

    /// The bubble's Retry: a failed selection is asked again, once, as a new press asks (the same
    /// source, target and provider, `detectParagraphs: false`, never preparing). Nothing for any other
    /// state: no Retry shows while loading, with a translation, or for an `.unavailable` selection.
    public func retry() {
        guard var current = state, case .failed = current.translation else { return }
        current.translation = .translating(downloadProgress: nil)
        state = current
        launch(current)
    }

    /// The reader's own translation of `source` → `target` works again after it had failed or waited
    /// for a pack (the reader's translation model calls this once per such recovery): a failed
    /// selection of that same pair is asked again once, as `retry` asks. Nothing for another pair or
    /// a selection that is not failed (one loading, translated, unavailable, or none).
    public func readerRecovered(source: Language, target: Language) {
        guard let state, case .failed = state.translation, self.source == source, self.target == target else { return }
        retry()
    }

    /// Cancels any request and drops the selection.
    public func clear() {
        requestTask?.cancel()
        request += 1
        state = nil
    }

    private func launch(_ selection: WordSelection) {
        requestTask?.cancel()
        request += 1
        let mine = request
        guard let source else {
            apply(mine, selection, .unavailable(untranslatable ?? Self.untranslatableText))
            return
        }
        let (translateText, target, provider) = (translateText, target, provider)
        // Read now, at this request: a download that ended since the press is seen by the release.
        var readerDownload = self.readerDownload?(source, target)
        requestTask = Task { [weak self] in
          attempts: while true {
            // Created here, not before the task: the stream's work starts with it, and only a stream
            // this task iterates is cancelled by cancelling the task (created earlier, its work would
            // run on after a cancel that lands before the task's first iteration). A request cancelled
            // before its task first runs (a clear, a drag or another select in the same turn) creates
            // no stream at all: its work would reach the translator before seeing the cancel.
            if Task.isCancelled { return }
            let stream = translateText(
                paragraphs: [selection.word], sourceLanguage: source, targetLanguage: target, provider: provider,
                startIndex: 0, endIndex: 0, detectParagraphs: false, preparesMissingPacks: false
            )
            var notice: FallbackNote?
            var ended = false
            var waitsForReader = false
            for await update in stream {
                guard let self else { return }
                switch update {
                case let .fallbackNotice(requested, servedBy, reason):
                    notice = FallbackNote(requested: requested, servedBy: servedBy, reason: reason)
                case .partial(_, let text, _):
                    ended = true
                    self.apply(mine, selection, .ready(text: text, notice: notice))
                case .error(_, _, let short, _):
                    if !ended { self.apply(mine, selection, .failed(short)) }
                    ended = true
                case let .needsDownload(source, target, provider):
                    // The pair and the engine that would have answered (after a fallback, not the
                    // one chosen).
                    ended = true
                    if provider.usesModelPacks, readerDownload != nil {
                        waitsForReader = true
                    } else {
                        self.apply(mine, selection, .failed(provider.usesModelPacks
                            ? Self.packMissingText(
                                provider, source, target, fromBanner: self.readerShowsBanner?(source, target) ?? true)
                            : Self.needsDownloadText(provider, source, target)))
                    }
                // Never a pack state: under `preparesMissingPacks: false` the use case does not prepare.
                case .idle, .translating, .downloadingModel, .fetchingModel:
                    break
                }
            }
            // The reader is downloading the missing pack: its progress is shown until its download
            // ends, then the lookup asks once more (the pack is there, or the lookup fails).
            if waitsForReader, let reader = readerDownload {
                readerDownload = nil
                for await progress in reader {
                    guard let self else { return }
                    // A finished download (1) shows "Translating…", not a "100%" that would sit there.
                    self.apply(mine, selection, .translating(downloadProgress: progress.flatMap { $0 < 1 ? $0 : nil }))
                }
                continue attempts
            }
            // Ours (clear, drag, a new selection) ends quietly. A stream that ended with neither an
            // answer nor an error was cancelled by someone else: say so instead of Translating forever.
            if Task.isCancelled || ended { return }
            self?.apply(mine, selection, .failed(Self.interruptedText))
            return
          }
        }
    }

    /// Applies `translation` only if this is still the current request for the same selection.
    private func apply(_ mine: Int, _ selection: WordSelection, _ translation: SelectionTranslation) {
        guard var current = state, mine == request else { return }
        guard current.chapter == selection.chapter, current.paragraph == selection.paragraph,
              current.start == selection.start, current.end == selection.end else { return }
        current.translation = translation
        state = current
    }
}

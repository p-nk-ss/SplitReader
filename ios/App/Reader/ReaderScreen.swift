import MirrolitCore
import SwiftUI

/// The reader (`ReaderScreen.kt`, reading only): a full-screen destination without the tab bar or
/// navigation bar, drawn in the reading palette. Loading shows a spinner and Back, a failure its message and
/// "Go back", a book the row list with the top bar and the footer laid over it (they never resize
/// the list). Leaving the screen or the app going to the background makes the list report its
/// place at once (`flushPosition`). `onLeave` runs when the screen goes and again after every save
/// that arrives later (`ReaderViewModel.didLeave`): the Library re-reads its cards whatever the order.
/// Another `uri` makes another view model; the old book's list goes, reporting its place to the old
/// book.
struct ReaderScreen: View {
    let uri: String
    let makeViewModel: (String) -> ReaderViewModel
    let appearance: LiveAppearance
    var onLeave: () -> Void = {}

    /// Made when the screen first appears and again for another `uri` (the destination's builder
    /// runs on every update of the Library, so not in `init`).
    @State private var viewModel: ReaderViewModel?
    @Environment(\.dismiss) private var dismiss

    private var palette: ReaderPalette { appearance.palette }

    var body: some View {
        ZStack {
            Color(palette.bg).ignoresSafeArea()
            switch viewModel?.state ?? .loading {
            case .loading:
                // Back over the spinner: a slow or hung parse can be left (leaving cancels the
                // `.task`, and with it the load; nothing is saved).
                ProgressView().tint(Color(palette.accent)).controlSize(.large)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(alignment: .topLeading) {
                        ReaderBarButton.back(palette: palette) { dismiss() }.padding(.horizontal, 4)
                    }
            case .failed(let message):
                ReaderFailure(message: message, palette: palette) { dismiss() }
            case .ready(let content):
                if let viewModel {
                    ReaderReady(viewModel: viewModel, content: content, onBack: { dismiss() })
                        .id(ObjectIdentifier(viewModel))  // another book: another list
                }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .navigationBarBackButtonHidden(true)
        .preferredColorScheme(palette.isDark ? .dark : .light)
        // Leaving from any state (a book, its loading, its failure) ends the book's translation
        // and cuts its speech; `close` is idempotent, so the shown book's own `didLeave` may come
        // first.
        .onDisappear {
            viewModel?.translation?.close()
            viewModel?.speech?.stop()
        }
        .task(id: uri) {
            if viewModel?.uri != uri {
                // Another book: nothing of the old one's translation or speech runs on.
                viewModel?.translation?.close()
                viewModel?.speech?.stop()
                let model = makeViewModel(uri)
                model.onLeft = onLeave
                viewModel = model
            }
            await viewModel?.load()
        }
    }
}

/// The failure state (`ReaderErrorScreen`): the message and a "Go back" button.
private struct ReaderFailure: View {
    let message: String
    let palette: ReaderPalette
    let onBack: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicType

    var body: some View {
        VStack(spacing: 16) {
            Text(message)
                .font(ChromeFonts.serif(16, dynamicType: dynamicType))
                .foregroundStyle(Color(palette.ink))
                .multilineTextAlignment(.center)
            Button(action: onBack) {
                Text("Go back")
                    .font(ChromeFonts.serif(17, italic: true, dynamicType: dynamicType))
                    .foregroundStyle(Color(palette.bg))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color(palette.ink)))
            }
            .buttonStyle(.plain)
        }
        .padding(32)
    }
}

/// A shown book: the list, the bars over it, the sheets.
private struct ReaderReady: View {
    let viewModel: ReaderViewModel
    let content: ReaderContent
    let onBack: () -> Void

    /// Started when the book is shown (`onAppear`): the bars' 3.5 s start then, not while it loads.
    @State private var bars = ReaderBars()
    @State private var showDisplay = false
    @State private var showChapters = false
    @State private var showBookmarks = false
    /// The language picker, open on this tab.
    @State private var languagePicker: LanguagePickerTab?
    /// The translator picker: set by the top bar's Translator and the banners' Switch translator;
    /// set back by the sheet's dismissal.
    @State private var showTranslatorPicker = false
    @State private var flushToken = 0
    /// Display's "Word highlight on tap": on at each reader entry, never stored (Kotlin
    /// `remember { true }`).
    @State private var wordHighlight = ReaderSelectionChrome.wordHighlightAtEntry
    /// The chrome over the list as it is laid out now (`ReaderChromeFrames`): the list ignores
    /// touches there.
    @State private var chromeFrames: [CGRect] = []
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var appearance: ReadingAppearance { viewModel.appearance }
    private var translation: ReaderTranslationModel? { viewModel.translation }
    private var bookmarks: ReaderBookmarks? { viewModel.bookmarks }
    private var palette: ReaderPalette { ReaderPalette.of(appearance.theme) }

    var body: some View {
        ReaderList(
            content: content, appearance: appearance,
            translation: translation?.snapshot ?? .off,
            // The original's language (hyphenation, the column's side).
            sourceLanguage: translation.flatMap {
                OriginalLanguage.code(translatable: $0.translatable, source: $0.source, detection: $0.detection)
            },
            pendingJump: viewModel.pendingJump,
            startsAtTop: viewModel.startsAtTop, flushToken: flushToken,
            onJumpConsumed: { viewModel.consumePendingJump() },
            onPositionChanged: { viewModel.onReadingPositionChanged($0) },
            onBookEndChanged: { viewModel.bookEndChanged($0) },
            onVisibleRange: { translation?.visibleRange($0, $1) }, onDownload: { translation?.download($0) },
            barsVisible: bars.visible,
            // The grip's ratio is stored as the Display sheet's slider stores it.
            onSplitRatio: { viewModel.updateAppearance(AppearanceControls.set(\.splitRatio, $0)) },
            selection: ReaderSelectionChrome.listSelection(translation?.selection),
            wordHighlightEnabled: wordHighlight,
            onWordPressed: { translation?.selectWord(chapter: $0, paragraph: $1, utf16Offset: $2) },
            onSelectionDrag: { translation?.dragSelection(start: $0, end: $1) },
            onSelectionDragEnd: { translation?.selectionDragEnded() },
            chromeFrames: chromeFrames,
            onTap: { ReaderSelectionChrome.tapped(translation, bars: bars) })
        .overlay {
            if let notice = EmptyBookNotice.of(content.book, showIllustrations: appearance.showIllustrations) {
                EmptyBookNoticeView(notice: notice, palette: palette)
            }
        }
        .overlay(alignment: .top) {
            // The banners hang under the top bar and move up when it hides.
            VStack(spacing: 0) {
                if bars.visible {
                    ReaderTopBar(
                        title: content.book.title, author: content.book.author, chapterIndex: viewModel.currentChapterIndex,
                        palette: palette, languages: translation.map(LanguageBadges.of),
                        onLanguages: {
                            languagePicker = LanguageBadges.pickerTab(translatable: translation?.translatable ?? true)
                        },
                        onTranslator: { showTranslatorPicker = true },
                        onBack: onBack, onDisplay: { showDisplay = true }, onChapters: { showChapters = true },
                        isBookmarked: bookmarks?.isBookmarked(viewModel.position) ?? false,
                        onBookmarks: { showBookmarks = true })
                    .readerChrome()
                    .transition(barTransition(edge: .top))
                }
                if let translation {
                    TranslationBanners(
                        translation: translation, barsVisible: bars.visible, paneShown: appearance.showTranslation,
                        palette: palette, onSwitchTranslator: { showTranslatorPicker = true },
                        onShowBars: { bars.show() }, onChooseLanguage: { languagePicker = .source })
                }
                // Save's and Listen's notice (one per reader, a newer text replacing the older),
                // under the banners (at the top safe area while the bars hide); it takes no touches,
                // so it is not chrome.
                if let text = noticeText {
                    TransientNoticeView(text: text, palette: palette)
                        .padding(.top, 8)
                        .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: ReaderBars.animationSeconds), value: noticeText)
        }
        .modifier(ReaderBottomChrome(
            bubbleShown: bubble != nil, barsVisible: bars.visible,
            bubble: { maxHeight in
                if let bubble {
                    // Listen and Save keep the selection (Kotlin's `speak` and `onSaveWord` do not
                    // dismiss).
                    WordBubble(
                        content: bubble, palette: palette, maxHeight: maxHeight,
                        onListen: {
                            if let translation { viewModel.speech?.listen(from: translation) }
                        },
                        onSave: { viewModel.wordSaver?.save(saveRequest) },
                        onRetry: { translation?.retrySelection() }
                    ) {
                        translation?.clearSelection()
                    }
                }
            },
            footer: {
                ReaderStatusFooter(
                    chapterIndex: viewModel.currentChapterIndex, chapterCount: content.book.chapters.count,
                    progress: viewModel.progress, languages: translation.map { LanguageBadges.of($0).pair },
                    palette: palette)
                .transition(barTransition(edge: .bottom))
            }))
        .onPreferenceChange(ReaderChromeFrames.self) { chromeFrames = $0 }
        .animation(.easeInOut(duration: ReaderBars.animationSeconds), value: bars.visible)
        .animation(.easeInOut(duration: ReaderBars.animationSeconds), value: bubble != nil)
        .overlay(alignment: .topLeading) { positionProbe }
        .sheet(isPresented: $showDisplay) {
            DisplaySheet(appearance: appearance, wordHighlight: $wordHighlight) { viewModel.updateAppearance($0) }
        }
        .sheet(isPresented: $showChapters) {
            ChapterPickerSheet(
                book: content.book, current: viewModel.currentChapterIndex, palette: palette,
                onSelect: { viewModel.selectChapter($0) })
            .presentationDetents([.large])
        }
        .sheet(isPresented: $showBookmarks) {
            if let bookmarks {
                BookmarksSheet(
                    bookTitle: content.book.title, rows: BookmarkRow.rows(bookmarks.bookmarks, in: content.book),
                    isCurrentBookmarked: bookmarks.isBookmarked(viewModel.position), palette: palette,
                    onToggle: { _ = bookmarks.toggle(at: viewModel.position) },
                    onRemove: { _ = bookmarks.remove(chapter: $0, paragraph: $1) },
                    onJump: { viewModel.jumpToBookmark(chapter: $0, paragraph: $1) })
                .presentationDetents([.medium, .large])
            }
        }
        .sheet(item: $languagePicker) { tab in
            if let translation {
                LanguagePickerHost(translation: translation, tab: tab, palette: palette)
            }
        }
        // iOS's own sheet for System's languages, asked for by a tap (the paragraph's "Download and
        // translate", the banner's Download); when it is done the model asks again.
        .systemLanguageDownload(systemDownloadRequest) { request in
            Task { await translation?.systemDownloadFinished(request.source, request.target) }
        }
        // The translator picker (and the key sheet over it).
        .sheet(isPresented: $showTranslatorPicker) {
            if let translation {
                TranslatorPickerHost(translation: translation, palette: palette)
            }
        }
        // The key sheet is only ever over the picker: the picker's flag covers both.
        .onChange(of: showDisplay || showChapters || showBookmarks || languagePicker != nil || showTranslatorPicker) {
            _, open in
            ReaderSelectionChrome.sheetChanged(open: open, translation, bars: bars)
        }
        // The button and the sheet's toggle read `viewModel.position`, which the list reports 300 ms
        // after it last moved: opening the sheet reports the place it shows now (as leaving does).
        .onChange(of: showBookmarks) { _, open in
            if open { flushToken += 1 }
        }
        // iOS's own download sheet closes the selection too (it does not pause the bars, as before).
        .onChange(of: translation?.systemDownloadRequest != nil) { _, open in
            if open { translation?.clearSelection() }
        }
        .onChange(of: wordHighlight) { _, on in ReaderSelectionChrome.wordHighlightChanged(on, translation) }
        .onChange(of: bubble != nil, initial: true) { _, shown in bars.bubbleChanged(shown: shown) }
        .onChange(of: translation?.banner ?? .none, initial: true) { _, banner in bars.bannerChanged(banner) }
        .onChange(of: bubble) { old, new in
            // With VoiceOver: the bubble when it appears, its body when it becomes an answer.
            if let text = WordBubbleContent.announcement(from: old, to: new) {
                UIAccessibility.post(notification: .announcement, argument: text)
            }
        }
        .onChange(of: translation?.banner) { old, new in
            // With VoiceOver a new failure or needs-download banner is said once (a failure hidden
            // after the background never becomes `.failed`).
            if let text = TranslationBannerText.announcement(from: old, to: new) {
                UIAccessibility.post(notification: .announcement, argument: text)
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { flushToken += 1 }
            switch phase {
            case .background:
                translation?.backgrounded()
                viewModel.sessions?.appActiveChanged(false)
            case .active:
                translation?.foregrounded()
                viewModel.sessions?.appActiveChanged(true)
            default: break  // `.inactive` leaves the session running (Plan 4D Differs 3)
            }
        }
        .onAppear {
            bars.start()
            // The reading session runs while the book shows and the app is not in the background. The
            // tracker keeps these closures until the book's screen goes (`bookHidden`), so they hold
            // the view model weakly.
            viewModel.sessions?.bookShown(
                content.book, appActive: scenePhase != .background,
                position: { [weak viewModel] in viewModel?.position ?? .START },
                language: { [weak viewModel] in
                    let translation = viewModel?.translation
                    return ReadingSession.languageCode(
                        translatable: translation?.translatable ?? false, source: translation?.source,
                        detection: translation?.detection ?? .unknown)
                })
        }
        // The book's bookmarks from the moment it shows: the top bar's button is right before the
        // sheet first opens. Ends when the book's screen goes.
        .task { await bookmarks?.follow() }
        .onDisappear {
            flushToken += 1
            viewModel.sessions?.bookHidden()
            viewModel.didLeave()
        }
    }

    /// The reader's one notice's text (the word saver's and the speech's are the same object in
    /// the app).
    private var noticeText: String? {
        (viewModel.wordSaver?.notice ?? viewModel.speech?.notice)?.text
    }

    /// The bubble for the model's selection, nil while none is shown.
    private var bubble: WordBubbleContent? {
        guard let translation, let selection = translation.selection else { return nil }
        return WordBubbleContent.make(
            selection, source: translation.source, target: translation.target, canSave: saveRequest != nil)
    }

    /// What Save would store now: nil unless the selection is a WORD with a `.ready` translation.
    private var saveRequest: SaveWordRequest? {
        translation.flatMap { viewModel.wordSaver?.request(from: $0, book: content.book) }
    }

    /// The model's request for iOS's download sheet; the sheet's host sets it back to nil.
    private var systemDownloadRequest: Binding<SystemDownloadRequest?> {
        Binding(get: { translation?.systemDownloadRequest }, set: { translation?.systemDownloadRequest = $0 })
    }

    /// Slide and fade; fade only with Reduce Motion.
    private func barTransition(edge: Edge) -> AnyTransition {
        reduceMotion ? .opacity : .move(edge: edge).combined(with: .opacity)
    }

    /// Debug builds: the reported place as "c:p:o", for the smoke test.
    @ViewBuilder
    private var positionProbe: some View {
        #if DEBUG
        let p = viewModel.position
        // A String, not a literal: a localized key would group digits ("13 440").
        let value = "\(p.chapter):\(p.paragraph):\(p.offset)"
        Color.clear
            .frame(width: 1, height: 1)
            .accessibilityElement()
            .accessibilityLabel("Reading position")
            .accessibilityValue(value)
            .accessibilityIdentifier("reader_position")
        #endif
    }
}

/// The screen's part of the word selection (reader notes §7.1, §7.3): a tap closes a shown
/// selection and otherwise toggles the bars, never both; a sheet opening and Display's "Word
/// highlight on tap" turned off close it. The haptic is the list's, on the press itself.
@MainActor
enum ReaderSelectionChrome {
    /// "Word highlight on tap" when the reader opens: on.
    nonisolated static let wordHighlightAtEntry = true

    /// The model's selection as the list draws it.
    static func listSelection(_ s: WordSelection?) -> ListSelection? {
        s.map { ListSelection(chapter: $0.chapter, paragraph: $0.paragraph, range: $0.start..<$0.end) }
    }

    /// A tap on the list.
    static func tapped(_ translation: ReaderTranslationModel?, bars: ReaderBars) {
        if let translation, translation.selection != nil {
            translation.clearSelection()
        } else {
            bars.toggle()
        }
    }

    /// A sheet over the reader opened (`true`) or every one closed.
    static func sheetChanged(open: Bool, _ translation: ReaderTranslationModel?, bars: ReaderBars) {
        if open { translation?.clearSelection() }
        bars.sheetChanged(open: open)
    }

    /// Display's "Word highlight on tap" changed: off closes an open selection (the list stops
    /// taking long presses through `wordHighlightEnabled`).
    static func wordHighlightChanged(_ on: Bool, _ translation: ReaderTranslationModel?) {
        if !on { translation?.clearSelection() }
    }
}

/// The frames (window coordinates) of the reader's chrome laid over the list — the top bar, the
/// banners that take touches, the footer, the word bubble — collected for the list
/// (`ReaderList.chromeFrames`), whose hit test then finds nothing there (`ReaderCollectionView`):
/// no tap, press, button, grip or scroll of the list starts under the chrome. On the iPad simulator
/// UIKit's hit test went through this SwiftUI chrome to the list's text (a press on the footer
/// selected a word hidden under it); on the iPhone it did not. A view that is gone reports nothing.
struct ReaderChromeFrames: PreferenceKey {
    static let defaultValue: [CGRect] = []

    static func reduce(value: inout [CGRect], nextValue: () -> [CGRect]) {
        value.append(contentsOf: nextValue())
    }
}

extension View {
    /// This view is chrome over the reader's list: touches on it never reach the list.
    func readerChrome() -> some View {
        background {
            GeometryReader { proxy in
                Color.clear.preference(key: ReaderChromeFrames.self, value: [proxy.frame(in: .global)])
            }
        }
    }
}

/// The language code of the book's original text, for its hyphenation and its column's side: the
/// language translated from; for a book the translators lack, the language it was detected as
/// ("fi"); nil when none is known.
enum OriginalLanguage {
    static func code(translatable: Bool, source: Language?, detection: SourceDetection) -> String? {
        if translatable { return source?.code }
        if case .unsupported(let code) = detection { return code }
        return nil
    }
}

/// The language picker over the book's translation model: reading the model here keeps the open
/// sheet current (the pack's state arrives after `checkModel`).
private struct LanguagePickerHost: View {
    let translation: ReaderTranslationModel
    let tab: LanguagePickerTab
    let palette: ReaderPalette

    var body: some View {
        LanguagePickerSheet(
            tab: tab, detection: translation.detection, chosenSource: translation.chosenSource,
            target: translation.target, provider: translation.answering, modelStatus: translation.modelStatus,
            fallbackFrom: translation.fallback?.requested, palette: palette,
            onSelectSource: { translation.setSourceLanguage($0) },
            onSelectTarget: { translation.setTargetLanguage($0) },
            onOpen: { await translation.checkModel() })
    }
}

/// The translator picker over the book's translation model: reading the model here keeps the open
/// sheet on the settings' last published value (a key saved or cleared elsewhere, a provider
/// selected). Usage counted by a running segment is not published by itself: it shows at the next
/// publication — opening the picker reads the keys and usage again (`refreshConfig`), as does any
/// command.
struct TranslatorPickerHost: View {
    let translation: ReaderTranslationModel
    let palette: ReaderPalette

    /// The settings now; before their first value (never seen once a book shows), the provider alone.
    static func config(_ translation: ReaderTranslationModel) -> TranslatorConfigState {
        translation.config ?? TranslatorConfigState(current: translation.provider, configs: [:])
    }

    static func content(_ translation: ReaderTranslationModel) -> TranslatorPickerContent {
        TranslatorPickerContent.make(
            config(translation), systemSupportsPair: translation.systemSupportsPair, hasPair: true,
            canFillChapter: translation.canFillChapter)
    }

    var body: some View {
        let translation = translation
        TranslatorPickerSheet(
            content: Self.content(translation), config: Self.config(translation), palette: palette,
            onSelect: { p in Task { await translation.selectProvider(p) } },
            onConfigure: { p, key, secondary in
                Task { await translation.configureProvider(p, key: key, secondary: secondary) }
            },
            onClear: { p in Task { await translation.clearProvider(p) } },
            onResetUsage: { p in Task { await translation.resetUsage(p) } },
            onFillChapter: { translation.fillChapter() })
        .task { await translation.refreshConfig() }
    }
}

/// The reader's bars: shown at open, hidden `autoHideSeconds` later; a tap on the list toggles
/// them and a tap that shows them starts the full delay again; while a sheet or the word bubble is
/// open the timer is paused, and closing it starts the full delay again. Scrolling does nothing to them
/// (`ReaderScreen.kt:234-243`). While VoiceOver runs they never hide by themselves: Back, Display and
/// Chapters would leave the accessibility tree. While a persistent failure is the banner
/// (`holdsBars`) they never hide by themselves either, however they came to be shown: its card (and
/// its Switch translator) shows only with them (the user's answer of 2026-12-23); a tap still hides
/// them, and when the failure goes the full delay starts again. The timer starts with `start`, not at
/// init (SwiftUI builds a `@State` default on every pass of the view that holds it).
@MainActor
@Observable
final class ReaderBars {
    /// `READER_BARS_AUTO_HIDE_MS = 3500`.
    static let autoHideSeconds: TimeInterval = 3.5
    /// Slide and fade in or out.
    static let animationSeconds: TimeInterval = 0.25

    private(set) var visible = true
    private(set) var sheetOpen = false
    private(set) var bubbleShown = false
    /// The banner is a persistent failure (`holdsBars`).
    private(set) var failureHolds = false

    @ObservationIgnored private let clock: any ReaderListClock
    @ObservationIgnored private let voiceOverRunning: @MainActor () -> Bool
    @ObservationIgnored private var timer: (any ReaderListTimer)?
    @ObservationIgnored private var started = false

    init(
        clock: any ReaderListClock = SystemReaderListClock(),
        voiceOverRunning: @escaping @MainActor () -> Bool = { UIAccessibility.isVoiceOverRunning }
    ) {
        self.clock = clock
        self.voiceOverRunning = voiceOverRunning
    }

    /// The book is on screen: the first 3.5 s begin. Once.
    func start() {
        guard !started else { return }
        started = true
        restartTimer()
    }

    /// A tap on the list.
    func toggle() {
        visible.toggle()
        restartTimer()
    }

    /// Shown by a control (the compact pill of the needs-download banner or of a persistent failure),
    /// with the full delay (no delay at all while a persistent failure holds them); nothing when
    /// already shown.
    func show() {
        guard !visible else { return }
        toggle()
    }

    /// A sheet opened (`true`) or every sheet closed.
    func sheetChanged(open: Bool) {
        guard open != sheetOpen else { return }
        sheetOpen = open
        restartTimer()
    }

    /// The word bubble appeared (`true`) or went ("Differs" 5: while it is open the bars do not hide
    /// by themselves). A pause of its own: a sheet closing does not end it, nor it a sheet's.
    func bubbleChanged(shown: Bool) {
        guard shown != bubbleShown else { return }
        bubbleShown = shown
        restartTimer()
    }

    /// The translation banner changed: a persistent failure coming or going pauses the timer or
    /// starts the full delay again; any other change does nothing to the bars.
    func bannerChanged(_ banner: ReaderTranslationModel.Banner) {
        let holds = Self.holdsBars(banner)
        guard holds != failureHolds else { return }
        failureHolds = holds
        restartTimer()
    }

    /// Whether `banner` keeps the bars from hiding by themselves: a persistent failure (a missing or
    /// invalid key, a used-up quota, a pair the translator lacks), whose card holds Switch translator.
    /// Not a failure Retry may cure, nor System's needs-download card.
    static func holdsBars(_ banner: ReaderTranslationModel.Banner) -> Bool {
        if case .failed(_, _, persistent: true) = banner { return true }
        return false
    }

    /// Kotlin's `LaunchedEffect(barsVisible, anyDialogOpen)`: any change of either starts over.
    private func restartTimer() {
        timer?.cancel()
        timer = nil
        guard started, visible, !sheetOpen, !bubbleShown, !failureHolds, !voiceOverRunning() else { return }
        timer = clock.after(Self.autoHideSeconds) { [weak self] in
            // VoiceOver may have started during the delay.
            guard let self, !self.voiceOverRunning() else { return }
            self.visible = false
        }
    }
}

/// What the reader shows over a book with nothing to read (`EmptyBookNotice`): no paragraph, and no
/// picture shown.
enum EmptyBookNotice: Equatable {
    /// The book has pictures, but "Show illustrations" is off.
    case picturesHidden
    /// Neither text nor pictures.
    case nothingShowable

    static let title = "Nothing to read here"

    /// The notice for `book`, or nil when it has something to show.
    static func of(_ book: Book, showIllustrations: Bool) -> EmptyBookNotice? {
        let hasText = book.chapters.contains { !$0.paragraphs.isEmpty }
        let hasImages = book.chapters.contains { !$0.images.isEmpty }
        if hasText || (hasImages && showIllustrations) { return nil }
        return hasImages ? .picturesHidden : .nothingShowable
    }

    var message: String {
        switch self {
        case .picturesHidden:
            "This book has only images. Turn on Show illustrations in Display to see them."
        case .nothingShowable:
            "This book has no text Mirrolit can show. It may contain only images or use a layout that isn't supported yet."
        }
    }
}

private struct EmptyBookNoticeView: View {
    let notice: EmptyBookNotice
    let palette: ReaderPalette

    @Environment(\.dynamicTypeSize) private var dynamicType

    var body: some View {
        VStack(spacing: 8) {
            Text(EmptyBookNotice.title)
                .font(ChromeFonts.serif(20, weight: .medium, dynamicType: dynamicType))
                .foregroundStyle(Color(palette.ink))
            Text(notice.message)
                .font(ChromeFonts.serif(14, italic: true, dynamicType: dynamicType))
                .foregroundStyle(Color(palette.ink2))
                .multilineTextAlignment(.center)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Color(palette.bg))
        .padding(.horizontal, 32)
        .allowsHitTesting(false)
    }
}

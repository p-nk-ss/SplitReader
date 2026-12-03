import MirrolitCore
import SwiftUI

/// The reader (`ReaderScreen.kt`, reading only): a full-screen destination without the tab bar or
/// navigation bar, drawn in the reading palette. Loading shows a spinner, a failure its message and
/// "Go back", a book the row list with the top bar and the footer laid over it (they never resize
/// the list). Leaving the screen or the app going to the background makes the list report its
/// place at once (`flushPosition`); `onLeave` runs afterwards (the Library re-reads its cards).
struct ReaderScreen: View {
    let uri: String
    let makeViewModel: (String) -> ReaderViewModel
    let appearance: LiveAppearance
    var onLeave: () -> Void = {}

    /// Made once, when the screen first appears (the destination's builder runs on every update of
    /// the Library).
    @State private var viewModel: ReaderViewModel?
    @Environment(\.dismiss) private var dismiss

    private var palette: ReaderPalette { appearance.palette }

    var body: some View {
        ZStack {
            Color(palette.bg).ignoresSafeArea()
            switch viewModel?.state ?? .loading {
            case .loading:
                ProgressView().tint(Color(palette.accent)).controlSize(.large)
            case .failed(let message):
                ReaderFailure(message: message, palette: palette) { dismiss() }
            case .ready(let content):
                if let viewModel {
                    ReaderReady(viewModel: viewModel, content: content, onBack: { dismiss() }, onLeave: onLeave)
                }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .navigationBarBackButtonHidden(true)
        .preferredColorScheme(palette.isDark ? .dark : .light)
        .task(id: uri) {
            if viewModel == nil { viewModel = makeViewModel(uri) }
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
    let onLeave: () -> Void

    /// Made when the book is shown: the bars' 3.5 s start then, not while it loads.
    @State private var bars = ReaderBars()
    @State private var showDisplay = false
    @State private var showChapters = false
    @State private var flushToken = 0
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var appearance: ReadingAppearance { viewModel.appearance }
    private var palette: ReaderPalette { ReaderPalette.of(appearance.theme) }

    var body: some View {
        ReaderList(
            content: content, appearance: appearance, pendingJump: viewModel.pendingJump,
            startsAtTop: viewModel.startsAtTop, flushToken: flushToken,
            onJumpConsumed: { viewModel.consumePendingJump() },
            onPositionChanged: { viewModel.onReadingPositionChanged($0) },
            onBookEndChanged: { viewModel.bookEndChanged($0) },
            onTap: { bars.toggle() })
        .overlay {
            if let notice = EmptyBookNotice.of(content.book, showIllustrations: appearance.showIllustrations) {
                EmptyBookNoticeView(notice: notice, palette: palette)
            }
        }
        .overlay(alignment: .top) {
            if bars.visible {
                ReaderTopBar(
                    title: content.book.title, author: content.book.author, chapterIndex: viewModel.currentChapterIndex,
                    palette: palette, onBack: onBack, onDisplay: { showDisplay = true }, onChapters: { showChapters = true })
                .transition(barTransition(edge: .top))
            }
        }
        .overlay(alignment: .bottom) {
            if bars.visible {
                ReaderStatusFooter(
                    chapterIndex: viewModel.currentChapterIndex, chapterCount: content.book.chapters.count,
                    progress: viewModel.progress, palette: palette)
                .transition(barTransition(edge: .bottom))
            }
        }
        .animation(.easeInOut(duration: ReaderBars.animationSeconds), value: bars.visible)
        .overlay(alignment: .topLeading) { positionProbe }
        .sheet(isPresented: $showDisplay) {
            DisplaySheet(appearance: appearance) { viewModel.updateAppearance($0) }
        }
        .sheet(isPresented: $showChapters) {
            ChapterPickerSheet(
                book: content.book, current: viewModel.currentChapterIndex, palette: palette,
                onSelect: { viewModel.selectChapter($0) })
            .presentationDetents([.large])
        }
        .onChange(of: showDisplay || showChapters) { _, open in bars.sheetChanged(open: open) }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { flushToken += 1 }
        }
        .onDisappear {
            flushToken += 1
            // After this update, in which the list (if it is going) has reported its place.
            Task { @MainActor in onLeave() }
        }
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
        Color.clear
            .frame(width: 1, height: 1)
            .accessibilityElement()
            .accessibilityLabel("Reading position")
            .accessibilityValue("\(p.chapter):\(p.paragraph):\(p.offset)")
            .accessibilityIdentifier("reader_position")
        #endif
    }
}

/// The reader's bars: shown at open, hidden `autoHideSeconds` later; a tap on the list toggles
/// them and a tap that shows them starts the full delay again; while a sheet is open the timer is
/// paused, and closing it starts the full delay again. Scrolling does nothing to them
/// (`ReaderScreen.kt:234-243`).
@MainActor
@Observable
final class ReaderBars {
    /// `READER_BARS_AUTO_HIDE_MS = 3500`.
    static let autoHideSeconds: TimeInterval = 3.5
    /// Slide and fade in or out.
    static let animationSeconds: TimeInterval = 0.25

    private(set) var visible = true
    private(set) var sheetOpen = false

    @ObservationIgnored private let clock: any ReaderListClock
    @ObservationIgnored private var timer: (any ReaderListTimer)?

    init(clock: any ReaderListClock = SystemReaderListClock()) {
        self.clock = clock
        restartTimer()
    }

    /// A tap on the list.
    func toggle() {
        visible.toggle()
        restartTimer()
    }

    /// A sheet opened (`true`) or every sheet closed.
    func sheetChanged(open: Bool) {
        guard open != sheetOpen else { return }
        sheetOpen = open
        restartTimer()
    }

    /// Kotlin's `LaunchedEffect(barsVisible, anyDialogOpen)`: any change of either starts over.
    private func restartTimer() {
        timer?.cancel()
        timer = nil
        guard visible, !sheetOpen else { return }
        timer = clock.after(Self.autoHideSeconds) { [weak self] in self?.visible = false }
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

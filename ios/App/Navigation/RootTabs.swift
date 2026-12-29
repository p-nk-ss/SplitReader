import SwiftUI

/// The app's tabs: Library, Catalog, Almanac, Words, Settings (Android's order; five at most: a sixth
/// puts "More" on the iPhone).
/// Which one is selected belongs to `AppContainer.selectedTab` (`SelectedTab`: leaving a tab closes its
/// reader). A book file opened from another app ("Open in Mirrolit") switches to the Library and is
/// imported there. The whole app
/// takes the reading palette's light or dark scheme and its accent as tint (Android repaints every
/// screen in the palette; iOS keeps the system's own controls), never the system's dark mode.
struct RootTabs: View {
    let container: AppContainer
    #if DEBUG
    /// `-debugSpeech`'s silent output: its last utterance is the `debug_speech` probe's value.
    var speechProbe: DebugSpeechOutput?
    #endif

    var body: some View {
        TabView(selection: Binding(
            get: { container.selectedTab.tab }, set: { container.selectedTab.select($0) })
        ) {
            Tab("Library", systemImage: "books.vertical", value: AppTab.library) {
                LibraryScreen(
                    viewModel: container.libraryViewModel, summary: container.librarySummary,
                    appearance: container.appearance,
                    makeReader: { container.makeReaderViewModel(uri: $0, in: .library) })
                .overlay(alignment: .bottom) { notice }
            }
            Tab("Catalog", systemImage: "building.columns", value: AppTab.catalog) {
                CatalogScreen(
                    viewModel: container.catalogViewModel, covers: container.catalogCovers,
                    appearance: container.appearance,
                    makeReader: { container.makeReaderViewModel(uri: $0, in: .catalog) },
                    onReaderClosed: { container.libraryViewModel.refreshReadingData() })
                .overlay(alignment: .bottom) { notice }
            }
            Tab("Almanac", systemImage: "chart.bar", value: AppTab.almanac) {
                AlmanacScreen(viewModel: container.almanacViewModel, appearance: container.appearance)
                    .overlay(alignment: .bottom) { notice }
            }
            Tab("Words", systemImage: "character.book.closed", value: AppTab.words) {
                WordsScreen(viewModel: container.wordsViewModel, appearance: container.appearance)
                    .overlay(alignment: .bottom) { notice }
            }
            Tab("Settings", systemImage: "gearshape", value: AppTab.settings) {
                SettingsScreen(
                    entitlement: container.entitlement, appearance: container.appearance,
                    viewModel: container.settingsViewModel)
                .overlay(alignment: .bottom) { notice }
            }
        }
        .overlay(alignment: .topLeading) { speechProbeView }
        .libraryLimitAlert(isPresented: limitReached)
        .tint(Color(container.appearance.palette.accent))
        .preferredColorScheme(container.appearance.palette.isDark ? .dark : .light)
        .onOpenURL { url in
            container.selectedTab.select(.library)
            container.incomingFiles.handle(url)
        }
    }

    /// "Library is full", for the selected tab's view model (each asks only while its tab is selected).
    /// On the `TabView`, not in the tab's screen: the return to a tab asks in the very turn the tab is
    /// selected, and an alert asked for by a screen that is not in the window yet is never presented
    /// (seen hosted, in the full test run on both simulators).
    private var limitReached: Binding<Bool> {
        let (library, catalog) = (container.libraryViewModel, container.catalogViewModel)
        return Binding(
            get: { library.showLimitReached || catalog.showLimitReached },
            set: { shown in
                guard !shown else { return }
                if library.showLimitReached { library.showLimitReached = false }
                if catalog.showLimitReached { catalog.showLimitReached = false }
            })
    }

    /// The app's notice (`AppContainer.notice`), over every tab's screen: inside the tab, so it stands
    /// clear of the tab bar on both devices. It takes no touches.
    @ViewBuilder
    private var notice: some View {
        if let text = container.notice.text {
            TransientNoticeView(text: text, palette: container.appearance.palette)
                .padding(.bottom, 16)
        }
    }

    /// Debug, only with `-debugSpeech`: a 1 × 1 element whose value is the last utterance (as the
    /// reader's `reader_position` probe), for `ReadAloudSmokeUITests.testReadAloud`.
    @ViewBuilder
    private var speechProbeView: some View {
        #if DEBUG
        if let speechProbe {
            Color.clear
                .frame(width: 1, height: 1)
                .allowsHitTesting(false)
                .accessibilityElement()
                .accessibilityLabel("Last speech")
                .accessibilityValue(speechProbe.probeValue)
                .accessibilityIdentifier("debug_speech")
        }
        #endif
    }
}

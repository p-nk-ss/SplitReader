import SwiftUI

/// The app's tabs: Library, Catalog, Almanac, Words, Settings (Android's order; five at most: a sixth
/// puts "More" on the iPhone).
/// A book file opened from another app ("Open in Mirrolit") switches to the Library and is imported there. The whole app
/// takes the reading palette's light or dark scheme and its accent as tint (Android repaints every
/// screen in the palette; iOS keeps the system's own controls), never the system's dark mode.
struct RootTabs: View {
    let container: AppContainer
    #if DEBUG
    /// `-debugSpeech`'s silent output: its last utterance is the `debug_speech` probe's value.
    var speechProbe: DebugSpeechOutput?
    #endif

    enum Destination: Hashable {
        case library
        case catalog
        case almanac
        case words
        case settings
    }

    @State private var selection = Destination.library
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        TabView(selection: $selection) {
            Tab("Library", systemImage: "books.vertical", value: Destination.library) {
                LibraryScreen(
                    viewModel: container.libraryViewModel, summary: container.librarySummary,
                    appearance: container.appearance,
                    makeReader: { container.makeReaderViewModel(uri: $0) })
            }
            Tab("Catalog", systemImage: "building.columns", value: Destination.catalog) {
                CatalogScreen(
                    viewModel: container.catalogViewModel, covers: container.catalogCovers,
                    appearance: container.appearance,
                    makeReader: { container.makeReaderViewModel(uri: $0) },
                    onReaderClosed: { container.libraryViewModel.refreshReadingData() })
            }
            Tab("Almanac", systemImage: "chart.bar", value: Destination.almanac) {
                AlmanacScreen(viewModel: container.almanacViewModel, appearance: container.appearance)
            }
            Tab("Words", systemImage: "character.book.closed", value: Destination.words) {
                WordsScreen(viewModel: container.wordsViewModel, appearance: container.appearance)
            }
            Tab("Settings", systemImage: "gearshape", value: Destination.settings) {
                SettingsScreen(
                    entitlement: container.entitlement, appearance: container.appearance,
                    viewModel: container.settingsViewModel)
            }
        }
        .overlay(alignment: .topLeading) { speechProbeView }
        .tint(Color(container.appearance.palette.accent))
        .preferredColorScheme(container.appearance.palette.isDark ? .dark : .light)
        .onChange(of: scenePhase) { _, phase in
            // A catalog download the system cut in the background starts again on the return.
            container.catalogViewModel.scenePhaseChanged(active: phase == .active)
            // Speech stops when the app goes to the background (Android never stops).
            if SpeechLifecycle.stops(at: phase) { container.speechSynthesizer.stop() }
        }
        .onOpenURL { url in
            selection = .library
            container.incomingFiles.handle(url)
        }
    }

    /// Debug, only with `-debugSpeech`: a 1 × 1 element whose value is the last utterance (as the
    /// reader's `reader_position` probe), for `ReaderSmokeUITests.testReadAloud`.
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

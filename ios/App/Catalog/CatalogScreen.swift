import MirrolitCore
import SwiftUI

/// What the screen shows under the search field — the screen draws exactly this (the `when` of
/// `CatalogScreen.kt`, in its order). A list with an error is still a list: the error is the banner
/// above it.
enum CatalogContent: Equatable {
    case message(String, retry: Bool)
    case loading
    case list(label: String, books: [CatalogBook])

    static let noBooksFound = "No books found"
    /// Above the list of a source whose books the app does not download (`CatalogSource.opensInBrowser`).
    static let browserHint = "Download the EPUB in the browser, then open it in Mirrolit."
    static let searchToBegin = "Search by title or author to begin"

    @MainActor
    static func of(_ viewModel: CatalogViewModel) -> CatalogContent {
        if let error = viewModel.errorMessage, viewModel.books.isEmpty { return .message(error, retry: true) }
        if viewModel.isLoading && viewModel.books.isEmpty { return .loading }
        if viewModel.books.isEmpty && viewModel.hasSearched { return .message(noBooksFound, retry: false) }
        if viewModel.books.isEmpty { return .message(searchToBegin, retry: false) }
        return .list(label: viewModel.listLabel, books: viewModel.books)
    }
}

/// The Catalog (`CatalogScreen.kt`, its two sources; Google Drive is not ported): free public-domain
/// books to search and read. The system's components ("Differs from Android" 5) in the tabs' look
/// (`ChromeRole`): a navigation title, the search field in the navigation bar and a segmented source picker; the copy and the states are
/// Android's. The first search (the popular list) runs when the screen first appears, never before
/// the tab is opened. "Read" downloads the book into the library and opens the reader; a Standard Ebooks
/// book the library does not hold opens its page in the browser instead ("Get in browser"), and a line
/// under the source picker says how that goes; when the
/// reader closes, `onReaderClosed` runs (the Library re-reads its cards).
struct CatalogScreen: View {
    @Bindable var viewModel: CatalogViewModel
    let covers: CatalogCovers
    let appearance: LiveAppearance
    let makeReader: (String) -> ReaderViewModel
    let onReaderClosed: () -> Void

    init(
        viewModel: CatalogViewModel, covers: CatalogCovers, appearance: LiveAppearance,
        makeReader: @escaping (String) -> ReaderViewModel, onReaderClosed: @escaping () -> Void
    ) {
        self.viewModel = viewModel
        self.covers = covers
        self.appearance = appearance
        self.makeReader = makeReader
        self.onReaderClosed = onReaderClosed
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                header
                    .padding(.horizontal)
                if let message = viewModel.errorMessage, !viewModel.books.isEmpty {
                    CatalogErrorBanner(
                        message: message, palette: palette,
                        onRetry: viewModel.searchFailed ? { viewModel.retry() } : nil,
                        onDismiss: { viewModel.dismissError() })
                    .padding(.horizontal)
                }
                content
            }
            .chromeScreen(palette)
            .chromeTitle("Catalog", palette)
            // Always shown, as on the Words tab (the user's answer of 2026-12-19): on the iPad in
            // portrait the automatic placement collapsed it into a "Search" button.
            .searchable(
                text: query, placement: .navigationBarDrawer(displayMode: .always),
                prompt: "Search by title or author…")
            // iPad only: the title and the tab bar stay while the field is focused. Hiding them moved
            // the source tabs up, and the first tap on a tab only ended the search
            // (CatalogSmokeUITests.pickSource taps once). The iPhone keeps the system's look.
            .searchPresentationToolbarBehavior(SearchLook.toolbarBehavior)
            .navigationDestination(item: $viewModel.openedBook) { uri in
                ReaderScreen(uri: uri, makeViewModel: makeReader, appearance: appearance) {
                    onReaderClosed()
                }
            }
        }
        .task { viewModel.start() }
    }

    private var palette: ReaderPalette { appearance.palette }

    /// The field's text; only a real change is a new search (the field may write its text back).
    private var query: Binding<String> {
        Binding(
            get: { viewModel.query },
            set: { if $0 != viewModel.query { viewModel.onQueryChange($0) } })
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("FREE PUBLIC-DOMAIN BOOKS")
                .tracking(0.5)
                .chrome(.eyebrow, palette)
                .fixedSize(horizontal: false, vertical: true)
            Picker("Source", selection: Binding(
                get: { viewModel.selectedSource },
                set: { viewModel.onSourceSelected($0) })
            ) {
                ForEach(CatalogSource.allCases, id: \.self) { source in
                    Text(source.displayName).tag(source)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("catalog_source_picker")
            if viewModel.selectedSource.opensInBrowser {
                Text(CatalogContent.browserHint)
                    .chrome(.hint, palette)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("catalog_browser_hint")
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch CatalogContent.of(viewModel) {
        case .message(let text, let retry):
            Group {
                if retry {
                    VStack(spacing: 16) {
                        Text(text)
                            .chrome(.errorText, palette)
                            .multilineTextAlignment(.center)
                        Button("Retry") { viewModel.retry() }
                            .prominentButton(palette)
                    }
                    .padding()
                } else {
                    ChromeEmptyState(title: text, palette: palette)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .loading:
            ProgressView()
                .controlSize(.large)
                .tint(Color(palette.accent))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .list(let label, let books):
            List {
                Section {
                    ForEach(books, id: \.listKey) { book in
                        CatalogRow(
                            book: book, isDownloading: viewModel.downloadingKey == book.listKey,
                            action: viewModel.action(for: book),
                            enabled: viewModel.downloadingKey == nil, covers: covers, palette: palette,
                            onTap: { viewModel.downloadAndOpen(book) })
                        .chromeRow(palette)
                        .listRowInsets(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
                    }
                } header: {
                    ChromeSectionHeader(title: label, palette: palette)
                }
            }
            .listStyle(.insetGrouped)
            .scrollDismissesKeyboard(.immediately)
        }
    }
}

/// An error while a list is on screen (`CatalogScreen.kt`'s `ErrorBanner`): the message, "Dismiss",
/// and "Retry" for a failed search.
private struct CatalogErrorBanner: View {
    let message: String
    let palette: ReaderPalette
    let onRetry: (() -> Void)?
    let onDismiss: () -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                text
                Spacer(minLength: 0)
                actions
            }
            VStack(alignment: .leading, spacing: 8) {
                text
                HStack {
                    Spacer(minLength: 0)
                    actions
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .chromeCard(palette)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("catalog_error_banner")
    }

    private var text: some View {
        Text(message)
            .chrome(.errorText, palette)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var actions: some View {
        HStack(spacing: 8) {
            Button("Dismiss", action: onDismiss)
                .quietButton(palette)
            if let onRetry {
                Button("Retry", action: onRetry)
                    .prominentButton(palette)
                    .controlSize(.small)
            }
        }
    }
}

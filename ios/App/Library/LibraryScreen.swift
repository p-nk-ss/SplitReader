import MirrolitCore
import SwiftUI
import UniformTypeIdentifiers

/// The Library (Android's Home without the greeting, Differs 12): "Open book", search, the reading
/// summary (the week's line and the streak ribbon), the "Continue reading" card with "+N MIN TODAY",
/// the shelf filter and the grid of book cards. A tapped card opens the reader; when the reader closes,
/// the cards re-read their reading data (progress, excerpt). The screen is the summary's one `follow`
/// caller (its `.task`); the summary refreshes itself when the app becomes active (Differs 10).
struct LibraryScreen: View {
    @Bindable var viewModel: LibraryViewModel
    let summary: LibrarySummaryModel
    let appearance: LiveAppearance
    let makeReader: (String) -> ReaderViewModel

    @State private var showImporter = false
    /// What the picker offers, read as it opens (`openPicker`).
    @State private var pickerTypes: [UTType] = [.item]
    @State private var deleteSheet = DeleteBookSheetState()

    var body: some View {
        NavigationStack {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .chromeScreen(palette)
                .chromeTitle("Library", palette)
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Button(action: openPicker) { Text("Open book").chromeToolbarLabel(palette) }
                    }
                }
                // Always shown, as on the Words tab (the user's answer of 2026-12-19): the automatic
                // placement hid the field until the list was pulled down.
                .searchable(
                    text: $viewModel.query, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: "Search by title or author")
                // iPad only (`SearchLook`): seen in the iPad simulator without it, a first tap on the
                // shelf tabs while the field was focused did not select the tab
                // (LibrarySmokeUITests, "one tap on Unread …").
                .searchPresentationToolbarBehavior(SearchLook.toolbarBehavior)
                .navigationDestination(item: $viewModel.openedBook) { uri in
                    ReaderScreen(uri: uri, makeViewModel: makeReader, appearance: appearance) {
                        viewModel.refreshReadingData()
                    }
                }
        }
        // Files dims what is no book by its type; the import still judges the name and the content.
        .fileImporter(isPresented: $showImporter, allowedContentTypes: pickerTypes) { result in
            switch result {
            case .success(let url): viewModel.importBook(url, displayName: url.lastPathComponent)
            case .failure(let error): viewModel.pickerFailed(error)
            }
        }
        .overlay {
            if viewModel.isLoading {
                ZStack {
                    Color(palette.bg).opacity(0.95).ignoresSafeArea()
                    VStack(spacing: 24) {
                        ProgressView()
                            .controlSize(.large)
                            .tint(Color(palette.accent))
                            .accessibilityLabel("Opening book")
                            .accessibilityIdentifier("library_loading")
                        // A mis-picked large file need not hold the Library: every import running
                        // or waiting ends, keeping nothing.
                        Button(viewModel.isCancelling ? "Cancelling…" : "Cancel") { viewModel.cancelImports() }
                            .quietButton(palette)
                            .disabled(viewModel.isCancelling)
                            .accessibilityIdentifier("import_cancel_button")
                    }
                    .environment(\.chromeGround, .screen)
                }
            }
        }
        .sheet(item: $deleteSheet.pending) { pending in
            DeleteBookSheet(
                pending: Binding(get: { deleteSheet.pending ?? pending }, set: { deleteSheet.update($0) }),
                onDelete: {
                    if let deletion = deleteSheet.confirm() {
                        viewModel.deleteBook(deletion.uri, alsoReadingData: deletion.alsoReadingData)
                    }
                },
                onCancel: { deleteSheet.cancel() }, palette: palette)
        }
        .task { await summary.follow() }
    }

    private var palette: ReaderPalette { appearance.palette }

    private func openPicker() {
        pickerTypes = viewModel.pickerTypes()
        showImporter = true
    }

    /// The summary once both its streams have delivered (no "Start your streak" flashing over a reader's
    /// data).
    @ViewBuilder
    private var summaryRows: some View {
        if summary.hasLoaded {
            LibrarySummaryRows(summary: summary.summary, palette: palette)
        }
    }

    @ViewBuilder
    private var content: some View {
        if !viewModel.hasLoaded {
            // Until the first list arrives: neither "Your library is empty" nor the grid.
            Color.clear
        } else if viewModel.books.isEmpty {
            // Hidden under the loading overlay while an import runs. No summary above an empty library
            // (the user's answer of 2026-12-23; Android shows the ribbon): the history stays in the Almanac.
            emptyLibrary
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    let searching = !viewModel.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    // Shown while a search runs too, as Android's ribbon.
                    summaryRows
                    if !searching, let book = viewModel.continueReading {
                        ContinueReadingCard(
                            book: book, todayLine: summary.hasLoaded ? summary.summary.todayLine : nil,
                            palette: palette
                        ) {
                            viewModel.openBookFromLibrary(book.uri)
                        }
                    }
                    Picker("Shelf", selection: $viewModel.shelf) {
                        ForEach(ShelfFilter.allCases, id: \.self) { shelf in
                            Text("\(shelf.label) · \(viewModel.count(shelf))").tag(shelf)
                        }
                    }
                    .pickerStyle(.segmented)
                    grid
                }
                .padding(.horizontal)
                .padding(.bottom)
            }
        }
    }

    private var emptyLibrary: some View {
        ViewThatFits(in: .vertical) {
            emptyLibraryContent
            ScrollView { emptyLibraryContent }
        }
    }

    private var emptyLibraryContent: some View {
        ChromeEmptyState(
            title: "Your library is empty", symbol: "books.vertical",
            hint: "Tap “Open book” to add an EPUB, FB2 or MOBI.", palette: palette
        ) {
            Button("Open book", action: openPicker)
                .prominentButton(palette)
        }
    }

    @ViewBuilder
    private var grid: some View {
        switch viewModel.shelfContent {
        case .emptyShelf:
            ChromeEmptyState(title: "Nothing on this shelf yet", symbol: "books.vertical", palette: palette)
        case .noMatch(let query):
            ChromeEmptyState(
                title: "No books match", symbol: "magnifyingglass", hint: "Nothing found for “\(query)”.", palette: palette)
        case .books(let books):
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 132), spacing: 16, alignment: .top)], spacing: 20) {
                ForEach(books) { book in
                    Button { viewModel.openBookFromLibrary(book.uri) } label: {
                        BookCoverCard(book: book, palette: palette)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("book_card_\(book.title)")
                    .contextMenu {
                        Button("Delete book", systemImage: "trash", role: .destructive) {
                            deleteSheet.open(book)
                        }
                    }
                }
            }
        }
    }
}

/// The "Continue reading" card: the first started book that is not finished, where the reader
/// stopped (excerpt, else the synopsis), its progress, "+N MIN TODAY" when today (since local
/// midnight) has minutes (HeroLastOpenedCard), and a button. A tap anywhere opens it.
struct ContinueReadingCard: View {
    let book: BookItem
    let todayLine: String?
    let palette: ReaderPalette
    let onContinue: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicType

    var body: some View {
        // The cover above the text at the accessibility sizes: beside it a line held one word.
        let layout = dynamicType.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16)) : AnyLayout(HStackLayout(alignment: .top, spacing: 16))
        layout {
            BookCover(book: book)
                .frame(width: 96)
                .accessibilityHidden(true) // the title beside it is read

            VStack(alignment: .leading, spacing: 6) {
                Text(book.title)
                    .chrome(.heading, palette)
                    .lineLimit(2)
                Text("by \(book.author)")
                    .chrome(.rowSubtitle, palette, italic: true)
                    .lineLimit(1)
                if let excerpt = book.excerpt ?? book.synopsis {
                    Text(excerpt)
                        .chrome(.rowSubtitle, palette, italic: true)
                        .lineLimit(3)
                }
                Spacer(minLength: 4)
                ProgressView(value: Double(min(max(book.progress, 0), 1)))
                    .tint(Color(palette.accent))
                HStack {
                    Text("CH \(book.lastChapterIndex + 1) OF \(book.chapterCount)")
                    Spacer()
                    Text("\(percent(book.progress))%")
                }
                .chrome(.eyebrow, palette)
                if let todayLine {
                    Text(verbatim: todayLine)
                        .chrome(.eyebrow, palette)
                        .accessibilityIdentifier("continue_minutes_today")
                }
                Button("Continue reading", action: onContinue)
                    .prominentButton(palette)
                    .padding(.top, 4)
            }
        }
        .padding()
        .chromeCard(palette)
        .contentShape(ChromeCard.shape)
        .onTapGesture(perform: onContinue)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("continue_reading_card")
    }
}

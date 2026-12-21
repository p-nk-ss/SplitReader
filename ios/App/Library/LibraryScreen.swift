import MirrolitCore
import SwiftUI

/// The Library (Android's Home without the greeting, streak and minutes): "Open book", search, the
/// "Continue reading" card, the shelf filter and the grid of book cards. A tapped card opens the
/// reader; when the reader closes, the cards re-read their reading data (progress, excerpt).
struct LibraryScreen: View {
    @Bindable var viewModel: LibraryViewModel
    let appearance: LiveAppearance
    let makeReader: (String) -> ReaderViewModel

    @State private var showImporter = false
    @State private var deleteSheet = DeleteBookSheetState()

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Library")
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Open book") { showImporter = true }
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
        // Any file: the format is decided by its name and content, as Android's "*/*".
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.item]) { result in
            switch result {
            case .success(let url): viewModel.importBook(url, displayName: url.lastPathComponent)
            case .failure(let error): viewModel.pickerFailed(error)
            }
        }
        .overlay {
            if viewModel.isLoading {
                ZStack {
                    Rectangle().fill(.regularMaterial).ignoresSafeArea()
                    VStack(spacing: 24) {
                        ProgressView()
                            .controlSize(.large)
                            .accessibilityLabel("Opening book")
                            .accessibilityIdentifier("library_loading")
                        // A mis-picked large file need not hold the Library: every import running
                        // or waiting ends, keeping nothing.
                        Button(viewModel.isCancelling ? "Cancelling…" : "Cancel") { viewModel.cancelImports() }
                            .buttonStyle(.bordered)
                            .disabled(viewModel.isCancelling)
                            .accessibilityIdentifier("import_cancel_button")
                    }
                }
            }
        }
        .alert(viewModel.errorTitle, isPresented: errorShown) {
            Button("OK") { viewModel.dismissError() }
        } message: {
            Text(viewModel.errorMessage ?? "")
        }
        .libraryLimitAlert(isPresented: $viewModel.showLimitReached)
        .sheet(item: $deleteSheet.pending) { pending in
            DeleteBookSheet(
                pending: Binding(get: { deleteSheet.pending ?? pending }, set: { deleteSheet.update($0) }),
                onDelete: {
                    if let deletion = deleteSheet.confirm() {
                        viewModel.deleteBook(deletion.uri, alsoReadingData: deletion.alsoReadingData)
                    }
                },
                onCancel: { deleteSheet.cancel() })
        }
    }

    private var errorShown: Binding<Bool> {
        Binding(get: { viewModel.errorMessage != nil }, set: { if !$0 { viewModel.dismissError() } })
    }

    @ViewBuilder
    private var content: some View {
        if !viewModel.hasLoaded {
            // Until the first list arrives: neither "Your library is empty" nor the grid.
            Color.clear
        } else if viewModel.books.isEmpty {
            // Hidden under the loading overlay while an import runs.
            ContentUnavailableView {
                Label("Your library is empty", systemImage: "books.vertical")
            } description: {
                Text("Tap “Open book” to add an EPUB, FB2 or MOBI.")
            } actions: {
                Button("Open book") { showImporter = true }
                    .buttonStyle(.borderedProminent)
            }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    let searching = !viewModel.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    if !searching, let book = viewModel.continueReading {
                        ContinueReadingCard(book: book) { viewModel.openBookFromLibrary(book.uri) }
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

    @ViewBuilder
    private var grid: some View {
        switch viewModel.shelfContent {
        case .emptyShelf:
            ContentUnavailableView("Nothing on this shelf yet", systemImage: "books.vertical")
        case .noMatch(let query):
            ContentUnavailableView(
                "No books match", systemImage: "magnifyingglass", description: Text("Nothing found for “\(query)”."))
        case .books(let books):
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 132), spacing: 16, alignment: .top)], spacing: 20) {
                ForEach(books) { book in
                    Button { viewModel.openBookFromLibrary(book.uri) } label: {
                        BookCoverCard(book: book)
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
/// stopped (excerpt, else the synopsis), its progress and a button. A tap anywhere opens it.
struct ContinueReadingCard: View {
    let book: BookItem
    let onContinue: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            BookCover(book: book)
                .frame(width: 96)
                .accessibilityHidden(true) // the title beside it is read

            VStack(alignment: .leading, spacing: 6) {
                Text(book.title)
                    .font(.title3.weight(.semibold))
                    .lineLimit(2)
                Text("by \(book.author)")
                    .font(.subheadline.italic())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let excerpt = book.excerpt ?? book.synopsis {
                    Text(excerpt)
                        .font(.footnote.italic())
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
                Spacer(minLength: 4)
                ProgressView(value: Double(min(max(book.progress, 0), 1)))
                HStack {
                    Text("CH \(book.lastChapterIndex + 1) OF \(book.chapterCount)")
                    Spacer()
                    Text("\(percent(book.progress))%")
                }
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                Button("Continue reading", action: onContinue)
                    .buttonStyle(.borderedProminent)
                    .padding(.top, 4)
            }
        }
        .padding()
        .background(RoundedRectangle(cornerRadius: 16).fill(Color(.secondarySystemBackground)))
        .contentShape(RoundedRectangle(cornerRadius: 16))
        .onTapGesture(perform: onContinue)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("continue_reading_card")
    }
}

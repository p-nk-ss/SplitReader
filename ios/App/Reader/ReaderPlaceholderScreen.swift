import MirrolitCore
import SwiftUI

/// Stands in for the reader until Plan 1C: parses the book from its owned copy and shows its title,
/// author and chapter titles. A missing file or a failed parse shows the error and a Back button.
struct ReaderPlaceholderScreen: View {
    let uri: String
    let files: any BookFiles
    let parse: ParseBookUseCase

    @Environment(\.dismiss) private var dismiss
    @State private var state: LoadState = .loading

    enum LoadState {
        case loading
        case loaded(Book)
        case failed(String)
    }

    var body: some View {
        Group {
            switch state {
            case .loading:
                ProgressView()
            case .loaded(let book):
                List {
                    Section {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(book.title).font(.title2.weight(.semibold))
                            Text("by \(book.author)").font(.subheadline.italic()).foregroundStyle(.secondary)
                        }
                        .accessibilityIdentifier("reader_placeholder_title")
                    }
                    Section("Chapters") {
                        ForEach(book.chapters, id: \.index) { chapter in
                            Text(chapter.title)
                        }
                    }
                }
            case .failed(let message):
                ContentUnavailableView {
                    Label("Can't open this book", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    Button("Back") { dismiss() }
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .task(id: uri) { await load() }
    }

    private func load() async {
        guard let file = await files.bookFile(for: uri) else {
            state = .failed("Can't access this file — reopen it via \"Open book\".")
            return
        }
        do {
            switch try await parse(BookSource(file: file, fileName: file.lastPathComponent, key: uri)) {
            case .success(let book): state = .loaded(book)
            case .error(let message): state = .failed(message)
            }
        } catch {
            // Cancelled: the screen has gone.
        }
    }
}

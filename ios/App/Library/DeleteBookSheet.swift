import SwiftUI

/// The delete confirmation's state (Kotlin keeps it in `BookCoverCard`): which book is being
/// deleted and whether its reading data goes too. Every opening starts with the box unticked.
struct DeleteBookSheetState: Equatable {
    struct Pending: Equatable, Identifiable {
        let uri: String
        let title: String
        var alsoReadingData = false

        var id: String { uri }

        var message: String {
            "\"\(title)\" will be removed from your library. "
                + (alsoReadingData
                    ? "Your place, bookmarks and notes will be deleted with it."
                    : "Your place, bookmarks and notes are kept in case you add it again.")
        }
    }

    /// What "Delete" asks for.
    struct Deletion: Equatable {
        let uri: String
        let alsoReadingData: Bool
    }

    var pending: Pending?

    mutating func open(_ book: BookItem) {
        pending = Pending(uri: book.uri, title: book.title)
    }

    /// "Delete": the deletion to run, and the sheet closes.
    mutating func confirm() -> Deletion? {
        defer { pending = nil }
        return pending.map { Deletion(uri: $0.uri, alsoReadingData: $0.alsoReadingData) }
    }

    /// The sheet's edits (the toggle). Ignored once the sheet has closed: a toggle landing during
    /// the dismissal must not reopen it.
    mutating func update(_ edited: Pending) {
        if pending != nil { pending = edited }
    }

    mutating func cancel() {
        pending = nil
    }
}

/// The "Delete book" sheet: what goes, the toggle for the reading data, Delete and Cancel.
struct DeleteBookSheet: View {
    @Binding var pending: DeleteBookSheetState.Pending
    let onDelete: () -> Void
    let onCancel: () -> Void
    let palette: ReaderPalette

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(pending.message)
                        .chrome(.rowSubtitle, palette)
                    Toggle(isOn: $pending.alsoReadingData) {
                        Text("Also delete my reading progress, bookmarks and notes").chrome(.rowTitle, palette)
                    }
                        .accessibilityIdentifier("delete_book_also_data_checkbox")
                }
                .chromeRow(palette)
                Section {
                    Button(role: .destructive, action: onDelete) { Text("Delete").chrome(.destructiveButton, palette) }
                    Button(role: .cancel, action: onCancel) { Text("Cancel").chrome(.quietButton, palette) }
                }
                .chromeRow(palette)
            }
            .chromeScreen(palette)
            .chromeSheetTitle("Delete book", palette)
        }
        .tint(Color(palette.accent))
        .presentationDetents([.medium, .large])
        .presentationBackground(Color(palette.bg))
    }
}

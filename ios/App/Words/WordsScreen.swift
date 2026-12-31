import MirrolitCore
import SwiftUI

/// The Words tab (WordsScreen.kt, WordsMasterPane.kt) with the system's components (the plan's "Differs
/// from Android" 10) in the tabs' look (`ChromeRole`): a split view, the list beside the word on regular width; on compact width the word
/// pushes over the list. The list column is Android's master pane: the count line, the language
/// pills, the words by date, the search in the navigation bar. A row's trash icon is the swipe
/// action "Delete" (also a VoiceOver action), which opens the same confirmation as the detail's.
/// The screen is `follow`'s one caller: its `.task` follows the words while it shows.
struct WordsScreen: View {
    @Bindable var viewModel: WordsViewModel
    let appearance: LiveAppearance

    @Environment(\.dynamicTypeSize) private var dynamicType
    /// The word whose note sheet shows.
    @State private var noteWord: SavedWord?

    init(viewModel: WordsViewModel, appearance: LiveAppearance) {
        self.viewModel = viewModel
        self.appearance = appearance
    }

    /// "\"<word>\" will be removed from your dictionary." (word_delete_body)
    static func deleteMessage(_ word: String) -> String {
        "\"\(word)\" will be removed from your dictionary."
    }

    static let emptyText = "No saved words yet"
    static let emptyHint = "Long-press any word in the reader\nto save it to your words."
    /// Words are saved, but the search matches none of them (the user's answer of 2026-12-19; Android
    /// shows "No saved words yet" there). A language filter never hides every word: its pill comes
    /// from every word, and it goes back to All when its last word goes.
    static let noMatchText = "No words match"

    var body: some View {
        NavigationSplitView {
            list
                .navigationSplitViewColumnWidth(ideal: 380)
                .chromeTitle("Words", palette)
                // Always shown, as Android's master pane: in a split view's compact column the
                // automatic placement hides the field until the list is pulled down (iPhone
                // simulator: no search field at rest, one under the title after a swipe down).
                .searchable(
                    text: $viewModel.query, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: "Search words…")
        } detail: {
            WordsDetailColumn(viewModel: viewModel, palette: palette) { noteWord = $0 }
        }
        // Behind both columns: on the iPad the strip under the status bar belongs to neither.
        .containerBackground(Color(palette.bg), for: .navigationSplitView)
        .background(Color(palette.bg).ignoresSafeArea())
        .overlay(alignment: .bottom) {
            if let text = viewModel.notice.text {
                TransientNoticeView(text: text, palette: palette)
                    .padding(.bottom, 16)
            }
        }
        .alert(
            "Delete word",
            // Only the buttons dismiss an alert, and each clears `pendingDelete` itself; a setter that
            // cleared it too could run before "Delete"'s action and turn it into a cancel.
            isPresented: Binding(get: { viewModel.pendingDelete != nil }, set: { _ in }),
            presenting: viewModel.pendingDelete
        ) { _ in
            Button("Delete", role: .destructive) { viewModel.confirmDelete() }
            Button("Cancel", role: .cancel) { viewModel.cancelDelete() }
        } message: { word in
            Text(Self.deleteMessage(word.word))
        }
        .sheet(item: $noteWord) { word in
            WordNoteSheet(note: word.note, palette: palette) { text in
                // Not kept: the write finishes even when the sheet or the screen goes.
                _ = viewModel.saveNote(word, note: text)
            }
        }
        .task { await viewModel.follow() }
    }

    private var palette: ReaderPalette { appearance.palette }

    private var list: some View {
        List(selection: $viewModel.selectedID) {
            VStack(alignment: .leading, spacing: 10) {
                Text(viewModel.countText)
                    .chrome(.eyebrow, palette)
                    .accessibilityIdentifier("words_count")
                pills
            }
            .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 0))
            .modifier(OnScreen())
            switch viewModel.content {
            case .noWords:
                empty
            case .noMatch:
                noMatch
            case .pending:
                // The two lists disagree for a moment: no message rather than a wrong one.
                EmptyView()
            case .words:
                ForEach(Array(viewModel.groups.enumerated()), id: \.element.label) { index, group in
                    Section {
                        ForEach(group.words, id: \.id) { word in
                            row(word)
                                .chromeSelectableRow(
                                    palette, selected: viewModel.selectedID == word.id,
                                    isLast: word.id == group.words.last?.id)
                        }
                    } header: {
                        ChromeSectionHeader(title: group.label.uppercased(), palette: palette)
                            .accessibilityIdentifier("words_group_\(index)")
                    }
                }
            }
        }
        // The same cards beside the word as over it: a sidebar's own style leaves them square.
        .listStyle(.insetGrouped)
        .chromeScreen(palette)
    }

    /// A row that is no card: it stands on the page.
    private struct OnScreen: ViewModifier {
        func body(content: Content) -> some View {
            content
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
        }
    }

    private var pills: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                pill("All", identifier: "words_pill_all", selected: viewModel.filter == .all) {
                    viewModel.filter = .all
                }
                ForEach(viewModel.languages, id: \.self) { code in
                    pill(
                        SavedWordList.badge(code), identifier: "words_pill_\(code)",
                        selected: viewModel.filter == .language(code)
                    ) {
                        viewModel.filter = .language(code)
                    }
                }
            }
        }
    }

    private func pill(
        _ label: String, identifier: String, selected: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            ChromeBadge(text: label, selected: selected, shape: .pill, palette: palette)
        }
        // Plain: a list row with several buttons would otherwise fire them all on a tap.
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(identifier)
    }

    private var empty: some View {
        ChromeEmptyState(
            title: Self.emptyText, symbol: "note.text", hint: Self.emptyHint, titleID: "words_empty",
            hintID: "words_empty_hint", palette: palette)
        .modifier(OnScreen())
    }

    /// The empty state's text without its icon and hint: there are words, none of them shown.
    private var noMatch: some View {
        ChromeEmptyState(title: Self.noMatchText, titleID: "words_no_match", palette: palette)
            .modifier(OnScreen())
    }

    private func row(_ word: SavedWord) -> some View {
        let badge = SavedWordList.badge(word.sourceLang)
        // One line each, whole at the accessibility sizes, where a line holds a word or two.
        let lines = dynamicType.isAccessibilitySize ? nil : 1
        return VStack(alignment: .leading, spacing: 2) {
            Text(word.word)
                .chrome(.rowTitle, palette, italic: true)
                .lineLimit(lines)
            HStack(spacing: 6) {
                Text(word.translation)
                    .chrome(.rowSubtitle, palette)
                    .lineLimit(lines)
                ChromeBadge(text: badge, palette: palette)
            }
        }
        .tag(word.id)
        .swipeActions(edge: .trailing) {
            // Not the destructive role: the row stays until the alert confirms.
            Button("Delete") { viewModel.requestDelete(word) }
                .tint(.red)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("\(word.word), \(word.translation)")
        .accessibilityValue(badge)
        .accessibilityIdentifier("word_row_\(word.sourceLang)_\(word.word)")
        .accessibilityAction(named: "Delete") { viewModel.requestDelete(word) }
    }
}

/// The detail column: the selected word's detail, or "Select a word" while none is selected (also
/// once the selected word is gone from every word, by any path: the view model then clears the
/// selection, and on compact width the detail pops back to the list).
struct WordsDetailColumn: View {
    let viewModel: WordsViewModel
    let palette: ReaderPalette
    let onAddNote: (SavedWord) -> Void

    var body: some View {
        if let word = viewModel.selected {
            WordDetailView(
                word: word, palette: palette,
                onAddNote: { onAddNote(word) },
                onPronounce: { viewModel.pronounce(word) },
                onDelete: { viewModel.requestDelete(word) })
        } else {
            ChromeEmptyState(
                title: "Select a word", symbol: "bookmark", titleID: "words_select_prompt", palette: palette)
            .frame(maxHeight: .infinity)
            .chromeScreen(palette)
        }
    }
}

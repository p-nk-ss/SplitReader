import SwiftUI

/// The note editor (WordsDetailPane.kt `NoteDialog`) as a sheet (the plan's "Differs from Android"
/// 10): "Edit note", the note pre-filled, a placeholder while empty. Save hands the text as typed
/// (no trim, no length limit) and dismisses; Cancel only dismisses. The reader palette's neutrals as
/// Android's dialog: the text `ink` on a card, the placeholder `ink3`, the cursor `accent`.
struct WordNoteSheet: View {
    let palette: ReaderPalette
    let onSave: (String) -> Void

    @State private var text: String
    @Environment(\.dismiss) private var dismiss

    static let title = "Edit note"
    static let placeholder = "Write your note…"

    init(note: String?, palette: ReaderPalette, onSave: @escaping (String) -> Void) {
        self.palette = palette
        self.onSave = onSave
        _text = State(initialValue: note ?? "")
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .topLeading) {
                TextEditor(text: $text)
                    .foregroundStyle(Color(palette.ink))
                    .chrome(.rowSubtitle, palette)
                    .tint(Color(palette.accent))
                    .scrollContentBackground(.hidden)
                    .chromeCard(palette)
                    .frame(minHeight: 120)
                    .accessibilityIdentifier("word_note_field")
                if text.isEmpty {
                    // TextEditor's own text inset: 5 pt across, 8 pt down.
                    Text(Self.placeholder)
                        .chrome(.hint, palette)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 8)
                        .allowsHitTesting(false)
                        .accessibilityIdentifier("word_note_placeholder")
                }
            }
            .padding()
            .chromeScreen(palette)
            .chromeSheetTitle(Self.title, palette)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Text("Cancel").chromeToolbarLabel(palette) }
                        .accessibilityIdentifier("word_note_cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        onSave(text)
                        dismiss()
                    } label: {
                        Text("Save").chromeToolbarLabel(palette)
                    }
                    .accessibilityIdentifier("word_note_save")
                }
            }
        }
        .presentationBackground(Color(palette.bg))
    }
}

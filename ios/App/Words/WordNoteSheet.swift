import SwiftUI

/// The note editor (WordsDetailPane.kt `NoteDialog`) as a sheet (the plan's "Differs from Android"
/// 10): "Edit note", the note pre-filled, a placeholder while empty. Save hands the text as typed
/// (no trim, no length limit) and dismisses; Cancel only dismisses.
struct WordNoteSheet: View {
    let onSave: (String) -> Void

    @State private var text: String
    @Environment(\.dismiss) private var dismiss

    static let title = "Edit note"
    static let placeholder = "Write your note…"

    init(note: String?, onSave: @escaping (String) -> Void) {
        self.onSave = onSave
        _text = State(initialValue: note ?? "")
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .topLeading) {
                TextEditor(text: $text)
                    .frame(minHeight: 120)
                    .accessibilityIdentifier("word_note_field")
                if text.isEmpty {
                    // TextEditor's own text inset: 5 pt across, 8 pt down.
                    Text(Self.placeholder)
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 8)
                        .allowsHitTesting(false)
                        .accessibilityIdentifier("word_note_placeholder")
                }
            }
            .padding()
            .navigationTitle(Self.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .accessibilityIdentifier("word_note_cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onSave(text)
                        dismiss()
                    }
                    .accessibilityIdentifier("word_note_save")
                }
            }
        }
    }
}

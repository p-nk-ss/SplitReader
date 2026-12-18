import MirrolitCore
import SwiftUI

/// The saved word in the Words tab's detail column (WordsDetailPane.kt `WordDetail`), top to bottom:
/// the source language chip, the word, the translation under its language, the context, the book,
/// the actions and the note. In the system's look (the plan's "Differs from Android" 10): the
/// colours are the system's, the faces and the copy Android's. `partOfSpeech` is never shown (no
/// writer sets it); "Pronounce" joins the action row in Plan 4C.
struct WordDetailView: View {
    let word: SavedWord
    let onAddNote: () -> Void
    let onDelete: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicType

    init(word: SavedWord, onAddNote: @escaping () -> Void, onDelete: @escaping () -> Void) {
        self.word = word
        self.onAddNote = onAddNote
        self.onDelete = onDelete
    }

    /// "<bookTitle> · ch. <chapterIndex + 1>"
    static func bookLine(_ word: SavedWord) -> String {
        "\(word.bookTitle) · \(chapterText(word))"
    }

    private static func chapterText(_ word: SavedWord) -> String {
        "ch. \(word.chapterIndex + 1)"
    }

    /// The context's font: its line height bounds the card (4 lines).
    static func contextFont(dynamicType: DynamicTypeSize = .large) -> Font {
        ChromeFonts.serif(14, italic: true, dynamicType: dynamicType)
    }

    static let contextLineLimit = 4

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                hero
                if !word.contextSnippet.kotlinTrim().isEmpty {
                    context
                }
                if !word.bookTitle.kotlinTrim().isEmpty {
                    book
                }
                actions
                if let note = word.note, !note.kotlinTrim().isEmpty {
                    noteCard(note)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)
        }
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(SavedWordList.badge(word.sourceLang))
                .font(ChromeFonts.mono(11, weight: .medium, dynamicType: dynamicType))
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 4))
                .accessibilityIdentifier("word_detail_language")
            Spacer().frame(height: 8)
            Text(word.word)
                .font(ChromeFonts.serif(64, weight: .semibold, italic: true, dynamicType: dynamicType))
                .lineLimit(3)
                .minimumScaleFactor(0.5)
                .accessibilityIdentifier("word_detail_word")
            Spacer().frame(height: 16)
            VStack(alignment: .leading, spacing: 4) {
                Text(SavedWordList.badge(word.targetLang))
                    .font(ChromeFonts.mono(11, dynamicType: dynamicType))
                    .tracking(1)
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("word_detail_target_language")
                Text(word.translation)
                    .font(ChromeFonts.serif(20, weight: .medium, dynamicType: dynamicType))
                    .accessibilityIdentifier("word_detail_translation")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private var context: some View {
        HStack(spacing: 0) {
            Rectangle()
                .fill(Color.accentColor)
                .frame(width: 3)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                label("context")
                Text("\"\(word.contextSnippet)\"")
                    .font(Self.contextFont(dynamicType: dynamicType))
                    .foregroundStyle(.secondary)
                    .lineLimit(Self.contextLineLimit)
                    .accessibilityIdentifier("word_detail_context")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    /// The book the word was saved from; no tap action (a book removed or deleted since keeps its
    /// title here, Review Focus 5).
    private var book: some View {
        HStack(spacing: 8) {
            Image(systemName: "book")
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
            Text(word.bookTitle)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text("· \(Self.chapterText(word))")
                .foregroundStyle(.tertiary)
                .fixedSize()
        }
        .font(ChromeFonts.mono(11, dynamicType: dynamicType))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.bookLine(word))
        .accessibilityIdentifier("word_detail_book")
    }

    private var actions: some View {
        HStack(spacing: 8) {
            chip("Add note", systemImage: "square.and.pencil", identifier: "word_detail_add_note", action: onAddNote)
            chip("Delete", systemImage: "trash", identifier: "word_detail_delete", destructive: true, action: onDelete)
        }
    }

    private func chip(
        _ title: String, systemImage: String, identifier: String, destructive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.system(size: 18))
                Text(title)
                    .font(ChromeFonts.mono(11, dynamicType: dynamicType))
            }
            .foregroundStyle(destructive ? Color.red : Color.secondary)
            .frame(maxWidth: .infinity, minHeight: 44)
            .padding(.vertical, 12)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityIdentifier(identifier)
    }

    /// The note; a tap opens the note sheet, as "Add note" does.
    private func noteCard(_ note: String) -> some View {
        Button(action: onAddNote) {
            VStack(alignment: .leading, spacing: 6) {
                label("note")
                Text(note)
                    .font(ChromeFonts.serif(14, dynamicType: dynamicType))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(.separator), lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(note)
        .accessibilityIdentifier("word_detail_note")
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(ChromeFonts.mono(11, dynamicType: dynamicType))
            .tracking(1)
            .foregroundStyle(.secondary)
    }
}

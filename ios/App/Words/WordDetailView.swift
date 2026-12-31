import MirrolitCore
import SwiftUI

/// The saved word in the Words tab's detail column (WordsDetailPane.kt `WordDetail`), top to bottom:
/// the source language chip, the word, the translation under its language, the context, the book,
/// the actions and the note. With the system's components (the plan's "Differs from Android" 10), in the
/// tabs' roles and card (`ChromeRole`), the language chip as a selected badge (white on Paper and
/// Sepia, `bg` on Night and AMOLED). The copy is Android's. `partOfSpeech` is never shown (no writer
/// sets it).
struct WordDetailView: View {
    let word: SavedWord
    let palette: ReaderPalette
    let onAddNote: () -> Void
    let onPronounce: () -> Void
    let onDelete: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicType

    init(
        word: SavedWord, palette: ReaderPalette, onAddNote: @escaping () -> Void,
        onPronounce: @escaping () -> Void, onDelete: @escaping () -> Void
    ) {
        self.word = word
        self.palette = palette
        self.onAddNote = onAddNote
        self.onPronounce = onPronounce
        self.onDelete = onDelete
    }

    /// "<bookTitle> · ch. <chapterIndex + 1>"
    static func bookLine(_ word: SavedWord) -> String {
        "\(word.bookTitle) · \(chapterText(word))"
    }

    private static func chapterText(_ word: SavedWord) -> String {
        "ch. \(word.chapterIndex + 1)"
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
        .chromeScreen(palette)
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 0) {
            ChromeBadge(text: SavedWordList.badge(word.sourceLang), selected: true, palette: palette)
                .accessibilityIdentifier("word_detail_language")
            Spacer().frame(height: 8)
            Text(word.word)
                .font(ChromeFonts.serif(64, weight: .semibold, italic: true, dynamicType: dynamicType))
                .foregroundStyle(Color(palette.ink))
                .lineLimit(3)
                .minimumScaleFactor(0.5)
                .accessibilityIdentifier("word_detail_word")
            Spacer().frame(height: 16)
            VStack(alignment: .leading, spacing: 4) {
                Text(SavedWordList.badge(word.targetLang))
                    .tracking(0.5)
                    .chrome(.eyebrow, palette)
                    .accessibilityIdentifier("word_detail_target_language")
                Text(word.translation)
                    .chrome(.heading, palette)
                    .accessibilityIdentifier("word_detail_translation")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .chromeCard(palette)
        }
    }

    private var context: some View {
        HStack(spacing: 0) {
            Rectangle()
                .fill(Color(palette.accent))
                .frame(width: 3)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                label("context")
                Text("\"\(word.contextSnippet)\"")
                    .chrome(.rowSubtitle, palette, italic: true)
                    .lineLimit(Self.contextLineLimit)
                    .accessibilityIdentifier("word_detail_context")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
        }
        .fixedSize(horizontal: false, vertical: true)
        .clipShape(ChromeCard.shape)
        .chromeCard(palette)
    }

    /// The book the word was saved from; no tap action (a book removed or deleted since keeps its
    /// title here, Review Focus 5).
    private var book: some View {
        HStack(spacing: 8) {
            Image(systemName: "book")
                .font(.system(size: 14))
                .foregroundStyle(Color(palette.ink3))
            Text(word.bookTitle)
                .lineLimit(1)
            // ink3, not Android's ink4: ink4 is never readable text here (ReaderPalette).
            Text("· \(Self.chapterText(word))")
                .fixedSize()
        }
        .chrome(.eyebrow, palette)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.bookLine(word))
        .accessibilityIdentifier("word_detail_book")
    }

    /// "Add note", "Pronounce" (Android's `Headphones`), "Delete" (WordsDetailPane.kt `ActionRow`).
    private var actions: some View {
        HStack(spacing: 8) {
            chip("Add note", systemImage: "square.and.pencil", identifier: "word_detail_add_note", action: onAddNote)
            chip("Pronounce", systemImage: "headphones", identifier: "word_detail_pronounce", action: onPronounce)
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
            }
            .foregroundStyle(Color((destructive ? ChromeRole.destructiveButton : .badge).color(palette)))
            .chrome(.badge, palette)
            .frame(maxWidth: .infinity, minHeight: 44)
            .padding(.vertical, 12)
            .background(Color(palette.bg3), in: ChromeCard.shape)
            .contentShape(ChromeCard.shape)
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
                    .chrome(.rowSubtitle, palette)
                    .multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .chromeCard(palette)
            .contentShape(ChromeCard.shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(note)
        .accessibilityIdentifier("word_detail_note")
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .tracking(0.5)
            .chrome(.eyebrow, palette)
    }
}

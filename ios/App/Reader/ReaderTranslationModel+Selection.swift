import Foundation
import MirrolitCore

/// The reader's word selection (the selection part of `ReaderViewModel.kt`; reader notes §7.2
/// items 8–9): a long press selects a word and looks it up at once, a handle drag widens it, its
/// release looks the range up once. The lookup goes through the engine's own use case with the
/// translator chosen (`resolve()` decides a fallback and its notice), in the language
/// `SelectionText.lookup` gives for the paragraph's published note; a paragraph shown as it is
/// (`needsModel`, `original`) is never looked up, so no language is prepared for it.
///
/// Nothing is downloaded by a lookup, on a press or a release (rulings T6-a, T6-c): the use case
/// never prepares a pack for it and decides after `resolve()`, for the engine that really answers.
/// A pack that is not installed fails the lookup with the pack-missing text (Core's
/// `SelectionTranslator`), unless the reader's engine is downloading that same pack at the request
/// (`readerDownloadProgress`): the lookup then shows that download's progress until it ends and asks
/// once more, still without preparing — it never fetches. The selection appears in the same turn as
/// the press.
///
/// The selection is dropped (and its request cancelled) on: a target change, a source change, a
/// provider change, a key saved for a provider or cleared from the current one, "Show translation"
/// turned off, a new book, `close()`, and a published snapshot that changes the selected
/// paragraph's lookup language or reason (`closeStaleSelection`). A translation arriving for
/// another paragraph, a banner, a fill or a scroll leave it alone. A selection never asks the
/// engine for anything: it moves no text and no reading position.
extension ReaderTranslationModel {
    /// A long press at `utf16Offset` of a paragraph's original text: selects the word there and looks
    /// it up. Nothing when the model is closed, the book or paragraph is unknown, or no word is there.
    /// In a Chinese or Japanese paragraph (its note's language, else the book's original language)
    /// the word is the tokenizer's token under the press.
    func selectWord(chapter: Int, paragraph: Int, utf16Offset: Int) {
        let language = SelectionText.pressLanguage(
            note: snapshot.note(chapter, paragraph),
            bookCode: OriginalLanguage.code(translatable: translatable, source: source, detection: detection))
        guard !isClosed, let text = paragraphText(chapter, paragraph),
              let range = SelectionText.word(in: text, at: utf16Offset, language: language, tokenizer: wordTokenizer)
        else { return }
        let word = (text as NSString).substring(with: NSRange(location: range.lowerBound, length: range.count))
        let lookup = currentLookup(chapter, paragraph)
        // A pressed selection is a word whatever its text; only a drag makes a sentence.
        selectionTranslator.select(
            word: word, chapter: chapter, paragraph: paragraph, start: range.lowerBound, end: range.upperBound,
            source: lookup.source, target: target, provider: provider, type: .word, untranslatable: lookup.reason)
    }

    /// A handle moved to `start`..<`end` (UTF-16 offsets into the selected paragraph): the range as
    /// `SelectionText.range` reads it from the translator's own state; nothing is requested.
    func dragSelection(start: Int, end: Int) {
        guard !isClosed, let current = selectionTranslator.state,
              let text = paragraphText(current.chapter, current.paragraph),
              let next = SelectionText.range(in: text, start: start, end: end, current: current.start..<current.end)
        else { return }
        selectionTranslator.dragTo(text: next.text, start: next.range.lowerBound, end: next.range.upperBound, type: next.type)
    }

    /// A handle was released (or its drag cancelled): the range is looked up once.
    func selectionDragEnded() {
        guard !isClosed else { return }
        selectionTranslator.dragEnd()
    }

    /// The bubble's Retry: a failed lookup is asked again once, as a new press asks (the translator's
    /// own source, target and provider; nothing prepared). Nothing while loading or translated.
    func retrySelection() {
        guard !isClosed else { return }
        selectionTranslator.retry()
    }

    /// Drops the selection and cancels its request.
    func clearSelection() {
        selectionTranslator.clear()
    }

    /// Reader notes §7.2 item 9 (Kotlin `closeStaleSelection`): the selection goes when the snapshot
    /// about to be published changes its paragraph's lookup language or reason; another note for it
    /// that looks up the same way keeps it.
    func closeStaleSelection(from old: TranslationSnapshot, to new: TranslationSnapshot) {
        guard let selected = selectionTranslator.state else { return }
        let before = old.note(selected.chapter, selected.paragraph), after = new.note(selected.chapter, selected.paragraph)
        guard before != after else { return }
        if SelectionText.lookup(note: before, bookSource: source, target: target)
            != SelectionText.lookup(note: after, bookSource: source, target: target) {
            clearSelection()
        }
    }

    /// The lookup a press in this paragraph gets now. `source` is nil exactly while the book is
    /// untranslatable.
    private func currentLookup(_ chapter: Int, _ paragraph: Int) -> (source: Language?, reason: String?) {
        SelectionText.lookup(note: snapshot.note(chapter, paragraph), bookSource: source, target: target)
    }
}

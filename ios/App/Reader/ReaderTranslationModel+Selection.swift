import Foundation
import MirrolitCore

/// The reader's word selection (the selection part of `ReaderViewModel.kt`; reader notes §7.2
/// items 8–9): a long press selects a word and looks it up at once, a handle drag widens it, its
/// release looks the range up once. The lookup goes through the engine's own use case with the
/// translator chosen (`resolve()` decides a fallback and its notice), in the language
/// `SelectionText.lookup` gives for the paragraph's published note; a paragraph shown as it is
/// (`needsModel`, `original`) is never looked up, so no language is prepared for it.
///
/// Nothing is downloaded by a lookup: when the translator that answers uses packs, its pack for the
/// lookup's pair is not installed and the reader's engine is not preparing one, the lookup fails
/// with `packMissingText` and makes no call. While the engine prepares the book's pack the lookup
/// joins that download and shows its progress.
///
/// The selection is dropped (and its request cancelled) on: a target change, a source change, a
/// provider change, a key saved for a provider or cleared from the current one, "Show translation"
/// turned off, a new book, `close()`, and a published snapshot that changes the selected
/// paragraph's lookup language or reason (`closeStaleSelection`). A translation arriving for
/// another paragraph, a banner, a fill or a scroll leave it alone. A selection never asks the
/// engine for anything: it moves no text and no reading position.
extension ReaderTranslationModel {
    /// The failure of a lookup whose pack is neither installed nor being downloaded by the reader.
    static func packMissingText(_ provider: TranslationProvider, _ source: Language, _ target: Language) -> String {
        "\(provider.displayName)'s \(LanguageName.english(source.code)) → \(LanguageName.english(target.code)) "
            + "language pack isn't downloaded yet"
    }

    /// A long press at `utf16Offset` of a paragraph's original text: selects the word there and looks
    /// it up. Nothing when the model is closed, the book or paragraph is unknown, or no word is there.
    func selectWord(chapter: Int, paragraph: Int, utf16Offset: Int) {
        guard !isClosed, let text = paragraphText(chapter, paragraph),
              let range = SelectionText.word(in: text, at: utf16Offset) else { return }
        let word = (text as NSString).substring(with: NSRange(location: range.lowerBound, length: range.count))
        let lookup = currentLookup(chapter, paragraph)
        selectionCheck?.cancel()
        selectionCheck = nil
        let select = { [selectionTranslator, target, provider] (source: Language?, untranslatable: String?) in
            // A pressed selection is a word whatever its text; only a drag makes a sentence.
            selectionTranslator.select(
                word: word, chapter: chapter, paragraph: paragraph, start: range.lowerBound, end: range.upperBound,
                source: source, target: target, provider: provider, type: .word, untranslatable: untranslatable)
        }
        guard let source = lookup.source, answering.usesModelPacks else {
            return select(lookup.source, lookup.reason)
        }
        // The pack check is asynchronous: the old selection goes now, so neither it nor a drag of it
        // outlives the press.
        selectionTranslator.clear()
        selectionCheck = Task { [weak self] in
            guard let self else { return }
            let wouldDownload = await lookupWouldDownload(from: source)
            // Cancelled by any clearing event; a note published meanwhile that changed the lookup
            // drops the press rather than look the word up in the wrong language.
            guard !Task.isCancelled, !isClosed, currentLookup(chapter, paragraph) == lookup else { return }
            selectionCheck = nil
            if wouldDownload {
                select(nil, Self.packMissingText(answering, source, target))
            } else {
                select(source, nil)
            }
        }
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

    /// Drops the selection and cancels its request (also a press still waiting for its pack check).
    func clearSelection() {
        selectionCheck?.cancel()
        selectionCheck = nil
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

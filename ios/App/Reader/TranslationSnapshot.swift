import MirrolitCore

/// A pack download for a paragraph's own language (Android `LanguageDownload`): running with its
/// progress (0…1, nil when unknown), or failed.
enum LanguageDownload: Equatable, Sendable {
    case running(Float?)
    case failed
}

/// What the reader list draws in the translation column (Android `chapterTranslations`,
/// `paragraphNotes`, `ParagraphNotesUi.downloads`). `.off` is one column: nothing of a translation.
struct TranslationSnapshot: Equatable, Sendable {
    /// Two columns: the original and its translation.
    var shown: Bool
    /// The share of the row's width the original column takes.
    var splitRatio: Float
    /// The language of the translation column (its hyphenation and accessibility language).
    var target: Language?
    /// chapter → its paragraphs' translations ("" or missing: none yet).
    var translations: [Int: [String]]
    /// chapter → paragraph → why the paragraph's translation is not an ordinary one.
    var notes: [Int: [Int: ParagraphNote]]
    /// The pack downloads of paragraphs' own languages (`ParagraphNote.needsModel`).
    var downloads: [Language: LanguageDownload]

    static let off = TranslationSnapshot(
        shown: false, splitRatio: ReadingDefaults.SPLIT_RATIO, target: nil, translations: [:], notes: [:], downloads: [:])

    /// The translation of paragraph `paragraph` of `chapter`; "" when there is none.
    func text(_ chapter: Int, _ paragraph: Int) -> String {
        guard let texts = translations[chapter], texts.indices.contains(paragraph) else { return "" }
        return texts[paragraph]
    }

    func note(_ chapter: Int, _ paragraph: Int) -> ParagraphNote? {
        notes[chapter]?[paragraph]
    }

    /// What the translation column of paragraph `paragraph` of `chapter`, whose text is `original`,
    /// shows (Android ReaderPane.kt:380-466); nil while the translation is not shown.
    func column(_ chapter: Int, _ paragraph: Int, original: String) -> TranslationColumn? {
        guard shown else { return nil }
        let note = note(chapter, paragraph)
        let text = text(chapter, paragraph)
        // A blank original never waits (§3.3.6); a noted paragraph shows its note at once.
        if note == nil, text.isEmpty, !Self.isBlank(original) { return .placeholder }
        switch note {
        case let .needsModel(language, _):
            // Shown as it is, with the button that downloads its language's pack.
            return .text(original, note: note, download: downloads[language])
        case .original:
            return .text(original, note: note, download: nil)
        case .translatedFrom, nil:
            return .text(text, note: note, download: nil)
        }
    }

    /// The paragraphs whose translation column draws something else in `self` than in `old`, for a
    /// list whose columns are laid out the same in both (`shown`, `splitRatio` and `target` equal).
    /// Only the chapters whose translations or notes changed are compared paragraph by paragraph
    /// (an unchanged chapter's array is usually the same storage: equal at once), and a paragraph is
    /// named only when its drawn column really differs.
    func changedParagraphs(from old: TranslationSnapshot, originals: (Int, Int) -> String?) -> [(chapter: Int, paragraph: Int)] {
        var candidates: [Int: Set<Int>] = [:]
        for chapter in Set(translations.keys).union(old.translations.keys)
        where translations[chapter] != old.translations[chapter] {
            let new = translations[chapter] ?? [], before = old.translations[chapter] ?? []
            for p in 0..<max(new.count, before.count) {
                let a = p < new.count ? new[p] : "", b = p < before.count ? before[p] : ""
                if !a.unicodeScalars.elementsEqual(b.unicodeScalars) { candidates[chapter, default: []].insert(p) }
            }
        }
        for chapter in Set(notes.keys).union(old.notes.keys) where notes[chapter] != old.notes[chapter] {
            let new = notes[chapter] ?? [:], before = old.notes[chapter] ?? [:]
            for p in Set(new.keys).union(before.keys) where new[p] != before[p] {
                candidates[chapter, default: []].insert(p)
            }
        }
        let languages = Set(downloads.keys).union(old.downloads.keys).filter { downloads[$0] != old.downloads[$0] }
        if !languages.isEmpty {
            for (chapter, notes) in notes {
                for (p, note) in notes {
                    if case let .needsModel(language, _) = note, languages.contains(language) {
                        candidates[chapter, default: []].insert(p)
                    }
                }
            }
        }
        var changed: [(chapter: Int, paragraph: Int)] = []
        for (chapter, paragraphs) in candidates {
            for p in paragraphs {
                guard let original = originals(chapter, p) else { continue }
                if column(chapter, p, original: original) != old.column(chapter, p, original: original) {
                    changed.append((chapter, p))
                }
            }
        }
        return changed
    }

    /// Kotlin `isBlank`: empty or only white space.
    static func isBlank(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy(\.properties.isWhitespace)
    }
}

/// What one paragraph's translation column shows.
enum TranslationColumn: Equatable {
    /// The translation is awaited: three shimmering bars.
    case placeholder
    /// `text` under the note line (when `note`), with the download of the note's language.
    case text(String, note: ParagraphNote?, download: LanguageDownload?)

    static func == (a: TranslationColumn, b: TranslationColumn) -> Bool {
        switch (a, b) {
        case (.placeholder, .placeholder): true
        case let (.text(t1, n1, d1), .text(t2, n2, d2)):
            n1 == n2 && d1 == d2 && t1.unicodeScalars.elementsEqual(t2.unicodeScalars)
        default: false
        }
    }
}

import MirrolitCore

/// A pack download for a paragraph's own language (Android `LanguageDownload`): running with its
/// progress (0…1, nil when unknown), or failed.
enum LanguageDownload: Equatable, Sendable {
    case running(Float?)
    case failed
    /// System's languages are still missing after iOS's sheet closed: the system is asked again until
    /// they are here (iOS does not say whether it still downloads them).
    case waiting

    /// The download button's text for `download` (Android `ParagraphNoteLine`). It alone decides how
    /// the button looks: filled only for "Download and translate", taps ignored while "Downloading…".
    /// A progress outside 0…1 is clamped; one that is not a finite number reads as unknown.
    static func title(_ download: LanguageDownload?) -> String {
        switch download {
        case nil: "Download and translate"
        case let .running(progress?) where progress.isFinite:
            "Downloading… \(Int(min(max(progress, 0), 1) * 100))%"
        case .running: "Downloading…"
        case .failed: "Download failed — retry"
        case .waiting: "Not downloaded yet — retry"
        }
    }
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

    /// What a diff did, for tests: how many chapters' arrays it walked and how many texts' bytes it
    /// had to compare (a text with the same storage or another length is decided without that).
    struct DiffCost: Equatable {
        var chaptersWalked = 0
        var textsCompared = 0
    }

    /// The paragraphs whose translation column draws something else in `self` than in `old`, for a
    /// list whose columns are laid out the same in both (`shown`, `splitRatio` and `target` equal).
    /// One pass, no text decoded: a chapter whose array is the same storage in both is skipped; in a
    /// walked chapter each paragraph's text is decided by its storage, then its UTF-8 length, and only
    /// then its bytes (the engine copies a chapter's array and replaces one text: the others keep
    /// their storage). A candidate is named only when its drawn column really differs.
    func changedParagraphs(from old: TranslationSnapshot, originals: (Int, Int) -> String?) -> [(chapter: Int, paragraph: Int)] {
        var cost = DiffCost()
        return changedParagraphs(from: old, originals: originals, cost: &cost)
    }

    func changedParagraphs(
        from old: TranslationSnapshot, originals: (Int, Int) -> String?, cost: inout DiffCost
    ) -> [(chapter: Int, paragraph: Int)] {
        var candidates: [Int: Set<Int>] = [:]
        for chapter in Set(translations.keys).union(old.translations.keys) {
            let new = translations[chapter] ?? [], before = old.translations[chapter] ?? []
            if Self.sameStorage(new, before) { continue }
            cost.chaptersWalked += 1
            for p in 0..<max(new.count, before.count) {
                let a = p < new.count ? new[p] : "", b = p < before.count ? before[p] : ""
                if !Self.sameText(a, b, cost: &cost) { candidates[chapter, default: []].insert(p) }
            }
        }
        for chapter in Set(notes.keys).union(old.notes.keys) where notes[chapter] != old.notes[chapter] {
            let new = notes[chapter] ?? [:], before = old.notes[chapter] ?? [:]
            for p in Set(new.keys).union(before.keys) where new[p] != before[p] {
                candidates[chapter, default: []].insert(p)
            }
        }
        let languages = Set(downloads.keys).union(old.downloads.keys).filter {
            LanguageDownload.title(downloads[$0]) != LanguageDownload.title(old.downloads[$0])
        }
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

    /// The two arrays are one storage (or both empty): equal without looking at a text.
    static func sameStorage(_ a: [String], _ b: [String]) -> Bool {
        guard a.count == b.count else { return false }
        if a.isEmpty { return true }
        return a.withUnsafeBufferPointer { pa in b.withUnsafeBufferPointer { pb in pa.baseAddress == pb.baseAddress } }
    }

    /// Exactly the same text (its UTF-8 bytes): by storage, then length, then bytes; never decoded.
    static func sameText(_ a: String, _ b: String) -> Bool {
        var cost = DiffCost()
        return sameText(a, b, cost: &cost)
    }

    static func sameText(_ a: String, _ b: String, cost: inout DiffCost) -> Bool {
        var a = a, b = b
        guard a.utf8.count == b.utf8.count else { return false }
        let oneStorage = a.withUTF8 { pa in b.withUTF8 { pb in pa.baseAddress == pb.baseAddress } }
        if oneStorage { return true }
        cost.textsCompared += 1
        return a.withUTF8 { pa in b.withUTF8 { pb in pa.elementsEqual(pb) } }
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
            // What is drawn: the note, the button's text (it decides the button's style), the text.
            n1 == n2 && LanguageDownload.title(d1) == LanguageDownload.title(d2) && TranslationSnapshot.sameText(t1, t2)
        default: false
        }
    }
}

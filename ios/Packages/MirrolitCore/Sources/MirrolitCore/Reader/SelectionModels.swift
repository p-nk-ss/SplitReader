import Foundation

/// What the reader selected (`SelectionType.kt`): a long-pressed word, or a range dragged out with
/// the handles that holds a space.
public enum SelectionType: Sendable {
    case word, sentence
}

/// The selection's translation as the bubble shows it (`SelectionTranslation` in `WordSelection.kt`).
public enum SelectionTranslation: Equatable, Sendable {
    /// A handle is being dragged: "Release to translate"; nothing is requested.
    case pending
    /// Waiting for the answer; a progress 0…1 while the model is downloaded, nil = "Translating…".
    case translating(downloadProgress: Float?)
    /// The answer, with the fallback notice when another translator served it.
    case ready(text: String, notice: FallbackNote?)
    /// Why there is no answer: a short text without button references.
    case failed(String)
}

/// The fallback notice of the segment that translated the selection (Kotlin keeps the whole
/// `TranslationState.FallbackNotice`).
public struct FallbackNote: Equatable, Sendable {
    public let requested, servedBy: TranslationProvider
    public let reason: FallbackReason

    public init(requested: TranslationProvider, servedBy: TranslationProvider, reason: FallbackReason) {
        self.requested = requested
        self.servedBy = servedBy
        self.reason = reason
    }
}

/// The reader's selection (`WordSelection.kt`): its text, where it is, and its translation.
public struct WordSelection: Equatable, Sendable {
    public var word: String
    public var chapter, paragraph: Int
    /// UTF-16 offsets into the paragraph's text; `end` is exclusive.
    public var start, end: Int
    public var type: SelectionType
    public var translation: SelectionTranslation

    public init(
        word: String, chapter: Int, paragraph: Int, start: Int, end: Int, type: SelectionType = .word,
        translation: SelectionTranslation = .pending
    ) {
        self.word = word
        self.chapter = chapter
        self.paragraph = paragraph
        self.start = start
        self.end = end
        self.type = type
        self.translation = translation
    }
}

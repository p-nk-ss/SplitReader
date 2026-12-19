import Foundation

/// The language code of a paragraph's words (ParagraphNoteLine.kt:28-34): its own when the
/// paragraph is noted as another language — whatever happened to its translation — else the book's
/// (`bookCode`). The one answer the word popup's lookup, Save and Listen share, so a word is never
/// looked up, filed and spoken in different languages.
///
/// An `.original` code ending in "-latn" (romanised text, e.g. "hi-latn") is the book's: a voice for
/// another script reads it as gibberish. The test is case-sensitive, as Kotlin's `endsWith`.
public func wordLanguageCode(note: ParagraphNote?, bookCode: String) -> String {
    switch note {
    case let .translatedFrom(language): language.code
    case let .needsModel(language, _): language.code
    case let .original(code): code.kotlinHasSuffix("-latn") ? bookCode : code
    case nil: bookCode
    }
}

/// `wordLanguageCode` as a `Language` (ParagraphNoteLine.kt:37-38); `book` when the paragraph's
/// language is not one the app translates.
public func wordLanguage(note: ParagraphNote?, book: Language) -> Language {
    Language.fromCodeOrNull(wordLanguageCode(note: note, bookCode: book.code)) ?? book
}

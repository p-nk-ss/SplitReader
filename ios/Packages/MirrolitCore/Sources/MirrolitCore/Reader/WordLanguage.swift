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

/// The language Listen speaks a selection in (ReaderScreen.kt `speak` over ParagraphNoteLine.kt
/// `speechCode`). An untranslatable book speaks the code it was detected as, whatever the
/// paragraph's note (Kotlin replaces the code); detected as romanised text ("-latn", any case) or as
/// nothing it has no speech language (plan "Differs" 5: Android reads those with a Hindi or an
/// English voice). Otherwise `wordLanguageCode(note:bookCode:)` with `bookSource`'s code, or nil
/// when there is no `bookSource`. nil makes the caller say "no voice".
public func speechLanguageCode(
    note: ParagraphNote?, bookSource: Language?, translatable: Bool, detection: SourceDetection
) -> String? {
    if !translatable {
        switch detection {
        case let .unsupported(code): return code.kotlinHasSuffixIgnoringCase("-latn") ? nil : code
        case .unknown: return nil
        // Kotlin's `untranslatedCode` is null here, so the paragraph's code is spoken.
        case .supported: break
        }
    }
    guard let bookSource else { return nil }
    return wordLanguageCode(note: note, bookCode: bookSource.code)
}

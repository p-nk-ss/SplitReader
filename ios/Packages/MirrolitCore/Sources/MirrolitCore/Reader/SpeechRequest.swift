import Foundation

/// What one Listen, Pronounce or Test voice says: the text as given (the synthesizer trims it) and
/// the language's code; nil when there is no language to speak it in (the caller then says
/// "no voice").
public struct SpeechRequest: Equatable, Sendable {
    public let text: String
    public let languageCode: String?

    public init(text: String, languageCode: String?) {
        self.text = text
        self.languageCode = languageCode
    }

    /// Listen on `selection` (WORD or SENTENCE, any translation state): `selection.word`, never the
    /// translation, in `speechLanguageCode(…)`; nil without a selection. `note` is the selected
    /// paragraph's.
    public static func listen(
        selection: WordSelection?, note: ParagraphNote?, bookSource: Language?, translatable: Bool,
        detection: SourceDetection
    ) -> SpeechRequest? {
        guard let selection else { return nil }
        return SpeechRequest(
            text: selection.word,
            languageCode: speechLanguageCode(
                note: note, bookSource: bookSource, translatable: translatable, detection: detection
            )
        )
    }
}

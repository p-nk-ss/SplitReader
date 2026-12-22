import MirrolitCore

/// The reader's Listen (ReaderPane.kt's chip, ReaderScreen.kt `speak`, ReaderViewModel.kt `speak`),
/// as its own unit beside the reader's view model: it reads the translation model's public state and
/// speaks the selected original text, never its translation, in the language its lookup and Save use.
/// It never touches the selection, the bars, the translation or the reading position.
@MainActor
final class ReaderSpeech {
    let notice: TransientNotice
    private let synthesizer: any SpeechSynthesizer

    init(synthesizer: any SpeechSynthesizer, notice: TransientNotice) {
        self.synthesizer = synthesizer
        self.notice = notice
    }

    /// `SpeechRequest.listen` from the model's selection, that paragraph's note, `source`,
    /// `translatable` and `detection`; nil without a selection.
    static func request(from translation: ReaderTranslationModel) -> SpeechRequest? {
        let selection = translation.selection
        return SpeechRequest.listen(
            selection: selection,
            note: selection.flatMap { translation.snapshot.note($0.chapter, $0.paragraph) },
            bookSource: translation.source, translatable: translation.translatable,
            detection: translation.detection)
    }

    /// Speaks `request(from:)` through a `WordSpeaker` on `notice`; nothing without a selection. The
    /// selection, the bars and the translation are untouched.
    func listen(from translation: ReaderTranslationModel) {
        guard let request = Self.request(from: translation) else { return }
        WordSpeaker(synthesizer: synthesizer, notice: notice).speak(request)
    }

    /// The reader closed: cuts any speech (the plan's "Differs from Android" 2).
    func stop() {
        synthesizer.stop()
    }
}

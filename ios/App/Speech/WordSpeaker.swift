import MirrolitCore
import SwiftUI

/// One synthesizer and the notice of the screen that speaks (Android's three `speak` callers: the
/// reader's Listen, Words' Pronounce, Settings' Test voice). When there is no voice for the language
/// nothing is spoken and the notice says so (the plan's "Differs from Android" 1: Android reads the
/// text with an English voice instead).
@MainActor
struct WordSpeaker {
    /// The notice for a language without a voice (the user's answer of 2026-12-23, 4C Q4): the language's
    /// English name and where to add a voice; "No voice for this language" for a code that is not one of
    /// the app's languages (exactly, `Language.fromCodeOrNull`) or no language.
    static func noVoiceText(for code: String?) -> String {
        guard let language = code.flatMap(Language.fromCodeOrNull) else { return "No voice for this language" }
        return "No \(language.englishName) voice on this device — add one in Settings › Accessibility › Spoken Content"
    }

    /// The no-voice notice stays longer than the others (`TransientNotice.duration`): it is read to act on.
    static let noVoiceDuration = Duration.seconds(4)

    let synthesizer: any SpeechSynthesizer
    let notice: TransientNotice

    /// Speaks `request`. `.noVoice`, or a request with no language whose text is not blank
    /// (`kotlinTrim`), shows `noVoiceText(for:)` for `noVoiceDuration`; with no language it first calls
    /// `synthesizer.stop()` (as `.noVoice` cuts). `.speaking` and `.blank` show nothing.
    func speak(_ request: SpeechRequest) {
        guard let code = request.languageCode else {
            // Blank: nothing to say, so no voice is missing (as the synthesizer's `.blank`).
            guard !request.text.kotlinTrim().isEmpty else { return }
            synthesizer.stop()
            notice.show(Self.noVoiceText(for: nil), for: Self.noVoiceDuration)
            return
        }
        if synthesizer.speak(request.text, languageCode: code) == .noVoice {
            notice.show(Self.noVoiceText(for: code), for: Self.noVoiceDuration)
        }
    }
}

/// When the app's speech stops for a change of the app's activity (the plan's "Differs from Android"
/// 2: Android never stops): at `AppActivity`'s did-enter-background only (heard by `AppContainer`).
/// Resigning active (Control Centre, an alert, the app switcher) keeps it.
enum SpeechLifecycle {
    static func stops(at event: AppActivityEvent) -> Bool { event == .enteredBackground }
}

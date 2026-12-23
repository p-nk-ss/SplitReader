import MirrolitCore
import SwiftUI

/// One synthesizer and the notice of the screen that speaks (Android's three `speak` callers: the
/// reader's Listen, Words' Pronounce, Settings' Test voice). When there is no voice for the language
/// nothing is spoken and the notice says so (the plan's "Differs from Android" 1: Android reads the
/// text with an English voice instead).
@MainActor
struct WordSpeaker {
    static let noVoiceText = "No voice for this language"

    let synthesizer: any SpeechSynthesizer
    let notice: TransientNotice

    /// Speaks `request`. `.noVoice`, or a request with no language whose text is not blank
    /// (`kotlinTrim`), shows `noVoiceText`; with no language it first calls `synthesizer.stop()`
    /// (as `.noVoice` cuts). `.speaking` and `.blank` show nothing.
    func speak(_ request: SpeechRequest) {
        guard let code = request.languageCode else {
            // Blank: nothing to say, so no voice is missing (as the synthesizer's `.blank`).
            guard !request.text.kotlinTrim().isEmpty else { return }
            synthesizer.stop()
            notice.show(Self.noVoiceText)
            return
        }
        if synthesizer.speak(request.text, languageCode: code) == .noVoice {
            notice.show(Self.noVoiceText)
        }
    }
}

/// When the app's speech stops for a scene phase (the plan's "Differs from Android" 2: Android never
/// stops): `.background` only. Going `.inactive` (Control Centre, an alert, the app switcher) keeps it.
enum SpeechLifecycle {
    static func stops(at phase: ScenePhase) -> Bool { phase == .background }
}

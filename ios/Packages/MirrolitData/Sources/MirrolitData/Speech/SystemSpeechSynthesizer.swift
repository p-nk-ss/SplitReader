import AVFoundation
import Foundation
import MirrolitCore

/// The app's one synthesizer (TextToSpeechManager.kt with plan "Differs" 1, 3, 4, 6, 11): a new
/// `speak` cuts the running one (Android's QUEUE_FLUSH), a language without a voice speaks nothing
/// (never another language's voice), the audio session is active only while an utterance runs, and
/// there is no pending utterance.
@MainActor
public final class SystemSpeechSynthesizer: SpeechSynthesizer {
    private let preferences: any ReadingPreferences
    private let output: any SpeechOutput
    private let session: any SpeechAudioSession
    private let deviceLanguage: @MainActor () -> String
    /// Counts the utterances handed to the output; the latest one's number.
    private var latest = 0
    /// Whether the session was activated and not deactivated since.
    private var sessionActive = false

    public init(
        preferences: any ReadingPreferences,
        output: any SpeechOutput = AVSpeechOutput(),
        session: any SpeechAudioSession = SystemSpeechAudioSession(),
        deviceLanguage: @escaping @MainActor () -> String = { AVSpeechSynthesisVoice.currentLanguageCode() }
    ) {
        self.preferences = preferences
        self.output = output
        self.session = session
        self.deviceLanguage = deviceLanguage
    }

    public func speak(_ text: String, languageCode: String) -> SpeechOutcome {
        let trimmed = text.kotlinTrim()
        if trimmed.isEmpty { return .blank }
        output.stop()

        let system = output.systemVoice(for: languageCode)
        // Listing the voices is not free: only when the system voice is missing or not taken.
        let takesSystem = system.map { VoiceChoice.takes(system: $0, for: languageCode) } ?? false
        let installed = takesSystem ? [] : output.installedVoices()
        guard let voice = VoiceChoice.choose(
            code: languageCode, system: system, installed: installed, deviceLanguage: deviceLanguage()
        ) else { return .noVoice }

        let plan = UtterancePlan(
            text: trimmed,
            voiceIdentifier: voice,
            rate: SpeechTuning.utteranceRate(
                preferences.getTtsRate(),
                normal: AVSpeechUtteranceDefaultSpeechRate,
                minimum: AVSpeechUtteranceMinimumSpeechRate,
                maximum: AVSpeechUtteranceMaximumSpeechRate
            ),
            pitch: SpeechTuning.pitch(preferences.getTtsPitch())
        )

        // A failed activation is ignored: the speech is still tried.
        do {
            try session.activate()
            sessionActive = true
        } catch {}

        latest += 1
        let number = latest
        output.speak(plan) { [weak self] in self?.ended(number) }
        return .speaking
    }

    public func stop() {
        output.stop()
    }

    /// The utterance `number` ended: the session goes down only after the latest one.
    private func ended(_ number: Int) {
        guard number == latest, sessionActive else { return }
        sessionActive = false
        try? session.deactivate()
    }
}

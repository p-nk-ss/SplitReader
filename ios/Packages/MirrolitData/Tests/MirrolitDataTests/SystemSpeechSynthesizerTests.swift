import AVFoundation
import Foundation
import MirrolitCore
import Testing
@testable import MirrolitData

/// The app's one synthesizer (TextToSpeechManager.kt with plan "Differs" 1, 3, 4, 6, 11), through a
/// fake output and a fake audio session: nothing is spoken.
@MainActor
struct SystemSpeechSynthesizerTests {
    let log = SpeechCallLog()
    let store = InMemoryKeyValueStore()
    let preferences: ReadingProgressManager
    let output: FakeSpeechOutput
    let session: FakeSpeechAudioSession
    let synthesizer: SystemSpeechSynthesizer

    init() {
        preferences = ReadingProgressManager(store: store)
        output = FakeSpeechOutput(log: log)
        output.installed = [VoiceInfo(identifier: "v.en", language: "en-US")]
        output.system = ["de": VoiceInfo(identifier: "v.de", language: "de-DE")]
        session = FakeSpeechAudioSession(log: log)
        synthesizer = SystemSpeechSynthesizer(
            preferences: preferences, output: output, session: session, deviceLanguage: { "en-US" }
        )
    }

    @Test("speak stops, activates the session, then speaks the trimmed text in the system voice")
    func speakInOrder() {
        #expect(synthesizer.speak("  Brief ", languageCode: "de") == .speaking)
        #expect(log.entries == ["output.stop", "session.activate", "output.speak"])
        #expect(output.spoken == [
            UtterancePlan(text: "Brief", voiceIdentifier: "v.de", rate: AVSpeechUtteranceDefaultSpeechRate, pitch: 1.0),
        ])
    }

    @Test("the stored rate and pitch are mapped onto the utterance")
    func storedRateAndPitch() {
        preferences.saveTtsRate(2.0)
        preferences.saveTtsPitch(0.5)
        _ = synthesizer.speak("Brief", languageCode: "de")
        let plan = output.spoken.last
        #expect(plan?.rate == min(AVSpeechUtteranceDefaultSpeechRate * 2, AVSpeechUtteranceMaximumSpeechRate))
        #expect(plan?.pitch == 0.5)
    }

    @Test("a stored rate of 7 and a NaN pitch read as 2.0 and 1.0")
    func storedOutOfRangeValues() {
        preferences.saveTtsRate(7)
        preferences.saveTtsPitch(.nan)
        _ = synthesizer.speak("Brief", languageCode: "de")
        let plan = output.spoken.last
        #expect(plan?.rate == min(AVSpeechUtteranceDefaultSpeechRate * 2, AVSpeechUtteranceMaximumSpeechRate))
        #expect(plan?.pitch == 1.0)
    }

    @Test("without a system voice the installed voices are asked")
    func installedVoicesWithoutSystemVoice() {
        #expect(synthesizer.speak("Brief", languageCode: "en") == .speaking)
        #expect(output.calls.contains(.installedVoices))
        #expect(output.spoken.last?.voiceIdentifier == "v.en")
    }

    @Test("with a system voice the installed voices are never asked")
    func systemVoiceSkipsInstalledVoices() {
        _ = synthesizer.speak("Brief", languageCode: "de")
        #expect(!output.calls.contains(.installedVoices))
    }

    @Test("a personal system voice is not taken: the installed voices are asked and one of them speaks")
    func personalSystemVoiceFallsToInstalled() {
        output.system["en"] = VoiceInfo(identifier: "v.me", language: "en-US", isPersonal: true)
        #expect(synthesizer.speak("Brief", languageCode: "en") == .speaking)
        #expect(output.calls.contains(.installedVoices))
        #expect(output.spoken.last?.voiceIdentifier == "v.en")
    }

    @Test("a system voice of another language is not taken: an installed voice of the language speaks")
    func otherLanguageSystemVoiceFallsToInstalled() {
        output.system["en"] = VoiceInfo(identifier: "v.fr", language: "fr-FR")
        #expect(synthesizer.speak("Brief", languageCode: "en") == .speaking)
        #expect(output.spoken.last?.voiceIdentifier == "v.en")
    }

    @Test("a language without a voice cuts the speech, speaks nothing and leaves the session alone")
    func noVoice() {
        #expect(synthesizer.speak("Brief", languageCode: "la") == .noVoice)
        #expect(output.stopCount == 1)
        #expect(output.spoken.isEmpty)
        #expect(session.calls.isEmpty)
    }

    @Test("blank text does nothing at all, even after a speech")
    func blank() {
        #expect(synthesizer.speak("  \n", languageCode: "de") == .blank)
        #expect(synthesizer.speak("", languageCode: "de") == .blank)
        #expect(output.calls.isEmpty)
        #expect(session.calls.isEmpty)

        _ = synthesizer.speak("Brief", languageCode: "de")
        let calls = output.calls.count
        #expect(synthesizer.speak(" ", languageCode: "de") == .blank)
        #expect(output.calls.count == calls)
        #expect(output.stopCount == 1)
    }

    // MARK: The session follows the latest utterance (Review Focus 1)

    @Test("an older utterance's end leaves the session up; the latest one's ends it once")
    func latestUtteranceDeactivates() {
        _ = synthesizer.speak("A", languageCode: "de")
        _ = synthesizer.speak("B", languageCode: "de")
        output.end(0)
        #expect(session.deactivations == 0)
        output.end(1)
        #expect(session.deactivations == 1)
        output.end(1)
        #expect(session.deactivations == 1)
    }

    @Test("an utterance that ends inside the next speak's stop deactivates before the reactivation")
    func endsInsideStop() {
        output.endsOnStop = true
        _ = synthesizer.speak("A", languageCode: "de")
        _ = synthesizer.speak("B", languageCode: "de")
        #expect(session.calls == [.activate, .deactivate, .activate])
        output.end(1)
        #expect(session.calls == [.activate, .deactivate, .activate, .deactivate])
    }

    @Test("stop cuts the output; the cut utterance's end deactivates; a second stop touches no session")
    func stopThenEnd() {
        _ = synthesizer.speak("A", languageCode: "de")
        synthesizer.stop()
        #expect(output.stopCount == 2)
        output.end(0)
        #expect(session.calls == [.activate, .deactivate])
        synthesizer.stop()
        #expect(output.stopCount == 3)
        #expect(session.calls == [.activate, .deactivate])
    }

    @Test("a stop before any speech cuts the output and touches no session")
    func stopWithoutSpeech() {
        synthesizer.stop()
        #expect(output.calls == [.stop])
        #expect(session.calls == [])
    }

    @Test("a request without a voice cuts the speech; its end deactivates and nothing reactivates")
    func noVoiceAfterSpeech() {
        _ = synthesizer.speak("A", languageCode: "de")
        #expect(synthesizer.speak("B", languageCode: "la") == .noVoice)
        #expect(output.stopCount == 2)
        output.end(0)
        #expect(session.calls == [.activate, .deactivate])
    }

    @Test("a failed activation still speaks")
    func activationFailure() {
        session.activationError = FakeSpeechAudioSession.Scripted()
        #expect(synthesizer.speak("Brief", languageCode: "de") == .speaking)
        #expect(output.spoken.count == 1)
    }

    @Test("after a failed activation the utterance's end deactivates nothing")
    func failedActivationIsNotDeactivated() {
        session.activationError = FakeSpeechAudioSession.Scripted()
        _ = synthesizer.speak("Brief", languageCode: "de")
        output.end(0)
        #expect(session.calls == [.activate])
    }

    // MARK: AVSpeechOutput

    @Test("utterance(for:) carries the text, rate and pitch; an unknown voice is nil")
    func utteranceForPlan() {
        let utterance = AVSpeechOutput.utterance(
            for: UtterancePlan(text: "x", voiceIdentifier: "no.such.voice", rate: 0.3, pitch: 1.5)
        )
        #expect(utterance.speechString == "x")
        #expect(utterance.rate == 0.3)
        #expect(utterance.pitchMultiplier == 1.5)
        #expect(utterance.voice == nil)
    }
}

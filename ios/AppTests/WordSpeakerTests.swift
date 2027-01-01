import Foundation
import MirrolitCore
import MirrolitCoreTestSupport
import Testing
@testable import Mirrolit

/// `WordSpeaker` (Android's `speak` callers with the plan's "Differs from Android" 1): a language
/// without a voice speaks nothing and says so on the owner's notice.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct WordSpeakerTests {
    /// A speaker over `synthesizer` whose notice runs on `clock` and records what it announces.
    @MainActor
    private final class Rig {
        let synthesizer: FakeSpeechSynthesizer
        let clock = TestClock()
        var announced: [String] = []
        private(set) var notice: TransientNotice!

        init(noVoice: Set<String> = []) {
            synthesizer = FakeSpeechSynthesizer(noVoice: noVoice)
            notice = TransientNotice(clock: clock, announce: { [unowned self] in self.announced.append($0) })
        }

        var speaker: WordSpeaker { WordSpeaker(synthesizer: synthesizer, notice: notice) }
    }

    @Test("a request with a voice speaks its text in its language and shows no notice")
    func speaks() {
        let rig = Rig()

        rig.speaker.speak(SpeechRequest(text: "Brief", languageCode: "de"))

        #expect(rig.synthesizer.calls == [.speak(text: "Brief", code: "de")])
        #expect(rig.notice.text == nil)
        #expect(rig.announced == [])
    }

    @Test("a language of the app without a voice names it and the way out, announced once, shown 4 s")
    func noVoiceNamed() async throws {
        let rig = Rig(noVoice: ["de"])
        let text = "No German voice on this device — add one in Settings › Accessibility › Spoken Content"

        rig.speaker.speak(SpeechRequest(text: "Brief", languageCode: "de"))

        #expect(rig.synthesizer.calls == [.speak(text: "Brief", code: "de")])
        #expect(rig.notice.text == text)
        #expect(rig.announced == [text])
        await eventually { rig.clock.sleeperCount == 1 }
        rig.clock.advance(by: .seconds(2))
        // The notice's only sleeper is still asleep: nothing can hide it before 4 s.
        #expect(rig.clock.sleeperCount == 1, "the notice's timer ended at 2 s")
        #expect(rig.notice.text == text, "gone after 2 s: the no-voice notice shows 4 s")
        rig.clock.advance(by: .seconds(2))
        await eventually { rig.notice.text == nil }
        #expect(rig.notice.text == nil)
        #expect(rig.announced == [text])
    }

    @Test("every language of the app is named in the notice")
    func noVoiceTexts() {
        for language in Language.allCases {
            #expect(
                WordSpeaker.noVoiceText(for: language.code)
                    == "No \(language.englishName) voice on this device — add one in Settings › Accessibility › Spoken Content")
        }
        #expect(WordSpeaker.noVoiceText(for: "la") == "No voice for this language")
        #expect(WordSpeaker.noVoiceText(for: "de-AT") == "No voice for this language")
        #expect(WordSpeaker.noVoiceText(for: nil) == "No voice for this language")
    }

    @Test("a language without a Language case shows \"No voice for this language\", announced once, gone after 4 s")
    func noVoice() async throws {
        let rig = Rig(noVoice: ["la"])

        rig.speaker.speak(SpeechRequest(text: "Brief", languageCode: "la"))

        #expect(rig.synthesizer.calls == [.speak(text: "Brief", code: "la")])
        #expect(rig.notice.text == "No voice for this language")
        #expect(rig.announced == ["No voice for this language"])
        await eventually { rig.clock.sleeperCount == 1 }
        rig.clock.advance(by: .seconds(2))
        // The notice's only sleeper is still asleep: nothing can hide it before 4 s.
        #expect(rig.clock.sleeperCount == 1, "the notice's timer ended at 2 s")
        #expect(rig.notice.text == "No voice for this language", "gone after 2 s")
        rig.clock.advance(by: .seconds(2))
        await eventually { rig.notice.text == nil }
        #expect(rig.notice.text == nil)
        #expect(rig.announced == ["No voice for this language"])
    }

    @Test("a request with no language cuts the speech and shows the notice; a blank one does nothing")
    func noLanguage() {
        let rig = Rig()

        rig.speaker.speak(SpeechRequest(text: "Brief", languageCode: nil))

        #expect(rig.synthesizer.calls == [.stop])
        #expect(rig.notice.text == "No voice for this language")

        let blank = Rig()
        blank.speaker.speak(SpeechRequest(text: "  ", languageCode: nil))

        #expect(blank.synthesizer.calls == [])
        #expect(blank.notice.text == nil)
        #expect(blank.announced == [])
    }

    @Test("a blank text in a language is the synthesizer's .blank, and no notice")
    func blankInALanguage() {
        let rig = Rig()

        rig.speaker.speak(SpeechRequest(text: "  ", languageCode: "de"))

        #expect(rig.synthesizer.calls == [.speak(text: "  ", code: "de")])
        #expect(rig.synthesizer.speak("  ", languageCode: "de") == .blank, "precondition: the fake says .blank")
        #expect(rig.notice.text == nil)
        #expect(rig.announced == [])
    }
}

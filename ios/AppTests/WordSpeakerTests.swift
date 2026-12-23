import Foundation
import MirrolitCore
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

    @Test("a language without a voice shows \"No voice for this language\", announced once, gone after 2 s")
    func noVoice() async throws {
        let rig = Rig(noVoice: ["la"])

        rig.speaker.speak(SpeechRequest(text: "Brief", languageCode: "la"))

        #expect(rig.synthesizer.calls == [.speak(text: "Brief", code: "la")])
        #expect(rig.notice.text == "No voice for this language")
        #expect(rig.announced == ["No voice for this language"])
        await eventually { rig.clock.sleeperCount == 1 }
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

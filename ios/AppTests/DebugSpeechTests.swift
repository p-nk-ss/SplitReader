#if DEBUG
import Foundation
import MirrolitCore
import MirrolitData
import Testing
@testable import Mirrolit

/// -debugSpeech: the real synthesizer over the silent output and session, as the smoke test hears it.
@MainActor
struct DebugSpeechTests {
    private func made(noVoice: [String] = []) throws -> (any SpeechSynthesizer, DebugSpeechOutput) {
        var arguments = ["/path/Mirrolit", "-debugSpeech"]
        if !noVoice.isEmpty { arguments += ["-debugSpeechNoVoice", noVoice.joined(separator: ",")] }
        let preferences = ReadingProgressManager(store: InMemoryKeyValueStore())
        return try #require(DebugLaunch(arguments: arguments).speechSynthesizer(preferences: preferences))
    }

    @Test("a word is the probe's \"<voice>|<rate>|<pitch>|<text>|speaking\" at the default rate and pitch")
    func speaks() throws {
        let (synthesizer, output) = try made()
        #expect(output.probeValue == "")
        #expect(synthesizer.speak("  Brief\n", languageCode: "de") == .speaking)
        #expect(output.probeValue == "debug.de|0.50|1.00|Brief|speaking")
    }

    @Test("stop ends the utterance: the probe reads …|stopped")
    func stops() throws {
        let (synthesizer, output) = try made()
        _ = synthesizer.speak("Brief", languageCode: "de")
        synthesizer.stop()
        #expect(output.probeValue == "debug.de|0.50|1.00|Brief|stopped")
    }

    @Test("a code of -debugSpeechNoVoice has no voice: .noVoice, the probe unchanged")
    func noVoice() throws {
        let (synthesizer, output) = try made(noVoice: ["de"])
        #expect(synthesizer.speak("Brief", languageCode: "de") == .noVoice)
        #expect(output.probeValue == "")
        #expect(synthesizer.speak("Brief", languageCode: "en") == .speaking)
        #expect(output.probeValue == "debug.en|0.50|1.00|Brief|speaking")
    }
}
#endif

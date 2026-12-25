import MirrolitCore
@testable import Mirrolit

/// Kotlin's `FakeSpeechSynthesizer`, recording: every call in order; `.blank` for a blank text
/// (`kotlinTrim`), `.noVoice` for a code in `noVoice`, else `.speaking`. Nothing is spoken.
@MainActor
final class FakeSpeechSynthesizer: SpeechSynthesizer {
    enum Call: Equatable {
        case speak(text: String, code: String)
        case stop
    }

    private(set) var calls: [Call] = []
    var noVoice: Set<String>
    /// Runs at every `stop`, after it is recorded (a probe of what holds at that moment).
    var onStop: (() -> Void)?

    init(noVoice: Set<String> = []) {
        self.noVoice = noVoice
    }

    /// The codes of the `.speak` calls, in order (Kotlin's `spoken`).
    var spokenCodes: [String] {
        calls.compactMap { if case let .speak(_, code) = $0 { code } else { nil } }
    }

    func speak(_ text: String, languageCode: String) -> SpeechOutcome {
        calls.append(.speak(text: text, code: languageCode))
        if text.kotlinTrim().isEmpty { return .blank }
        return noVoice.contains(languageCode) ? .noVoice : .speaking
    }

    func stop() {
        calls.append(.stop)
        onStop?()
    }
}

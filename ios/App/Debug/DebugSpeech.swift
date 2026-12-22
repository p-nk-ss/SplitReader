#if DEBUG
import Foundation
import MirrolitData
import Observation

/// -debugSpeech: speaks nothing. Each language has a voice "debug.<code>" (the system voice for its
/// code), except the codes of -debugSpeechNoVoice. `speak` records the plan in `last` and never
/// ends it by itself; `stop` ends it (runs its onEnd) and marks it stopped. The real
/// `SystemSpeechSynthesizer` runs over it, so the app's rules all run (the trim, the voice choice,
/// the rate mapping, the stop); the smoke test reads `probeValue` from RootTabs' `debug_speech`.
@MainActor @Observable
final class DebugSpeechOutput: SpeechOutput {
    struct Last: Equatable {
        let plan: UtterancePlan
        var stopped: Bool
    }

    private(set) var last: Last?
    @ObservationIgnored private let noVoice: Set<String>
    /// The running utterance's end, run once by `stop`.
    @ObservationIgnored private var onEnd: (@MainActor () -> Void)?

    init(noVoice: Set<String>) {
        self.noVoice = noVoice
    }

    /// The probe's value: "<voice>|<rate>|<pitch>|<text>|speaking" or "…|stopped"; rate and pitch with
    /// two decimals, en_US_POSIX. "" before the first utterance.
    var probeValue: String {
        guard let last else { return "" }
        let posix = Locale(identifier: "en_US_POSIX")
        let rate = String(format: "%.2f", locale: posix, Double(last.plan.rate))
        let pitch = String(format: "%.2f", locale: posix, Double(last.plan.pitch))
        return "\(last.plan.voiceIdentifier)|\(rate)|\(pitch)|\(last.plan.text)|\(last.stopped ? "stopped" : "speaking")"
    }

    func systemVoice(for code: String) -> VoiceInfo? {
        guard !code.isEmpty, !noVoice.contains(code) else { return nil }
        return VoiceInfo(identifier: "debug.\(code)", language: code)
    }

    /// None: the system voice is the only one, so a code of -debugSpeechNoVoice has no voice at all.
    func installedVoices() -> [VoiceInfo] { [] }

    func speak(_ plan: UtterancePlan, onEnd: @escaping @MainActor () -> Void) {
        last = Last(plan: plan, stopped: false)
        self.onEnd = onEnd
    }

    func stop() {
        guard let end = onEnd else { return }
        onEnd = nil
        last?.stopped = true
        end()
    }
}

/// -debugSpeech's audio session: activates and deactivates nothing.
@MainActor
final class DebugSilentAudioSession: SpeechAudioSession {
    func activate() throws {}
    func deactivate() throws {}
}
#endif

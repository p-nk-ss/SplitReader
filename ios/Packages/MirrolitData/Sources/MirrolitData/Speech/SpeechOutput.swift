import AVFoundation
import Foundation

/// One utterance, before it becomes an AVSpeechUtterance.
public struct UtterancePlan: Equatable, Sendable {
    public let text: String
    public let voiceIdentifier: String
    /// AVSpeechUtterance.rate.
    public let rate: Float
    /// AVSpeechUtterance.pitchMultiplier.
    public let pitch: Float

    public init(text: String, voiceIdentifier: String, rate: Float, pitch: Float) {
        self.text = text
        self.voiceIdentifier = voiceIdentifier
        self.rate = rate
        self.pitch = pitch
    }
}

/// The speech engine seam (AVSpeechOutput in the app, a recording fake in tests, a silent one under
/// -debugSpeech).
@MainActor
public protocol SpeechOutput: AnyObject {
    /// `AVSpeechSynthesisVoice(language: code)`'s voice; nil when there is none.
    func systemVoice(for code: String) -> VoiceInfo?
    /// Every installed voice.
    func installedVoices() -> [VoiceInfo]
    /// Speaks `plan`; `onEnd` runs once, on the main actor, when it finishes or is cancelled.
    func speak(_ plan: UtterancePlan, onEnd: @escaping @MainActor () -> Void)
    /// `stopSpeaking(at: .immediate)`: the running utterance's `onEnd` follows (now or later).
    func stop()
}

/// AVSpeechSynthesizer behind `SpeechOutput`: the synthesizer is made on the first `speak`; its
/// delegate's didFinish / didCancel run the utterance's `onEnd` (matched by object identity) on the
/// main actor. Not unit-tested beyond `utterance(for:)` (device checklist).
@MainActor
public final class AVSpeechOutput: NSObject, SpeechOutput {
    private var synthesizer: AVSpeechSynthesizer?
    /// The utterances spoken and not yet ended, kept alive so their identities stay unique.
    private var running: [ObjectIdentifier: (utterance: AVSpeechUtterance, onEnd: @MainActor () -> Void)] = [:]

    public override init() {
        super.init()
    }

    /// The utterance for `plan`: its text, `AVSpeechSynthesisVoice(identifier:)`, rate and pitchMultiplier.
    public static func utterance(for plan: UtterancePlan) -> AVSpeechUtterance {
        let utterance = AVSpeechUtterance(string: plan.text)
        utterance.voice = AVSpeechSynthesisVoice(identifier: plan.voiceIdentifier)
        utterance.rate = plan.rate
        utterance.pitchMultiplier = plan.pitch
        return utterance
    }

    public func systemVoice(for code: String) -> VoiceInfo? {
        AVSpeechSynthesisVoice(language: code).map(Self.info)
    }

    public func installedVoices() -> [VoiceInfo] {
        AVSpeechSynthesisVoice.speechVoices().map(Self.info)
    }

    public func speak(_ plan: UtterancePlan, onEnd: @escaping @MainActor () -> Void) {
        let synthesizer = self.synthesizer ?? makeSynthesizer()
        let utterance = Self.utterance(for: plan)
        running[ObjectIdentifier(utterance)] = (utterance, onEnd)
        synthesizer.speak(utterance)
    }

    public func stop() {
        synthesizer?.stopSpeaking(at: .immediate)
    }

    private func makeSynthesizer() -> AVSpeechSynthesizer {
        let made = AVSpeechSynthesizer()
        made.delegate = self
        synthesizer = made
        return made
    }

    /// Runs the `onEnd` of the utterance `id` once; nothing for an unknown or ended one.
    private func ended(_ id: ObjectIdentifier) {
        guard let entry = running.removeValue(forKey: id) else { return }
        entry.onEnd()
    }

    private static func info(_ voice: AVSpeechSynthesisVoice) -> VoiceInfo {
        VoiceInfo(
            identifier: voice.identifier,
            language: voice.language,
            quality: voice.quality.rawValue,
            isNovelty: voice.voiceTraits.contains(.isNoveltyVoice),
            isPersonal: voice.voiceTraits.contains(.isPersonalVoice)
        )
    }
}

extension AVSpeechOutput: AVSpeechSynthesizerDelegate {
    public nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in self.ended(id) }
    }

    public nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in self.ended(id) }
    }
}

import Foundation
import Testing
@testable import MirrolitData

/// The order of the calls across a `FakeSpeechOutput` and a `FakeSpeechAudioSession` that share it.
@MainActor
final class SpeechCallLog {
    private(set) var entries: [String] = []
    func append(_ entry: String) { entries.append(entry) }
}

/// A `SpeechOutput` that speaks nothing: it records its calls in order, lists scripted voices and
/// keeps every `onEnd` for the test to deliver.
@MainActor
final class FakeSpeechOutput: SpeechOutput {
    enum Call: Equatable {
        case systemVoice(String)
        case installedVoices
        case speak(UtterancePlan)
        case stop
    }

    private let log: SpeechCallLog?
    private(set) var calls: [Call] = []
    /// The system voice by code (`AVSpeechSynthesisVoice(language:)`).
    var system: [String: VoiceInfo] = [:]
    var installed: [VoiceInfo] = []
    /// Every `onEnd` handed to `speak`, in order.
    private(set) var onEnds: [@MainActor () -> Void] = []
    /// When set, `stop()` delivers the current (latest) utterance's `onEnd` synchronously, once.
    var endsOnStop = false
    private var currentEnded = true

    init(log: SpeechCallLog? = nil) { self.log = log }

    var spoken: [UtterancePlan] {
        calls.compactMap { if case let .speak(plan) = $0 { plan } else { nil } }
    }

    var stopCount: Int { calls.filter { $0 == .stop }.count }

    func systemVoice(for code: String) -> VoiceInfo? {
        calls.append(.systemVoice(code))
        return system[code]
    }

    func installedVoices() -> [VoiceInfo] {
        calls.append(.installedVoices)
        return installed
    }

    func speak(_ plan: UtterancePlan, onEnd: @escaping @MainActor () -> Void) {
        calls.append(.speak(plan))
        log?.append("output.speak")
        onEnds.append(onEnd)
        currentEnded = false
    }

    func stop() {
        calls.append(.stop)
        log?.append("output.stop")
        if endsOnStop, !currentEnded, let last = onEnds.last {
            currentEnded = true
            last()
        }
    }

    /// Delivers the `onEnd` of the utterance `index` (0 = the first spoken).
    func end(_ index: Int) {
        guard onEnds.indices.contains(index) else {
            Issue.record("no utterance \(index) was spoken (\(onEnds.count) were)")
            return
        }
        if index == onEnds.count - 1 { currentEnded = true }
        onEnds[index]()
    }
}

/// A `SpeechAudioSession` that records `activate` / `deactivate`; the activation can be scripted to throw.
@MainActor
final class FakeSpeechAudioSession: SpeechAudioSession {
    enum Call: Equatable { case activate, deactivate }
    struct Scripted: Error {}

    private let log: SpeechCallLog?
    private(set) var calls: [Call] = []
    var activationError: (any Error)?

    init(log: SpeechCallLog? = nil) { self.log = log }

    var deactivations: Int { calls.filter { $0 == .deactivate }.count }

    func activate() throws {
        calls.append(.activate)
        log?.append("session.activate")
        if let activationError { throw activationError }
    }

    func deactivate() throws {
        calls.append(.deactivate)
        log?.append("session.deactivate")
    }
}

import Foundation

/// The read-aloud values: the only clamps (SettingsViewModel.kt `coerceIn`; plan "Differs" 7: a
/// stored value is clamped on read too) and the mapping onto an utterance's rate ("Differs" 4).
/// Core does not import AVFoundation: Data passes its constants.
public enum SpeechTuning {
    /// `value` clamped into `ReadingDefaults.TTS_RATE_RANGE`; not finite → `TTS_RATE`.
    public static func rate(_ value: Float) -> Float {
        clamp(value, into: ReadingDefaults.TTS_RATE_RANGE, otherwise: ReadingDefaults.TTS_RATE)
    }

    /// `value` clamped into `ReadingDefaults.TTS_PITCH_RANGE`; not finite → `TTS_PITCH`.
    public static func pitch(_ value: Float) -> Float {
        clamp(value, into: ReadingDefaults.TTS_PITCH_RANGE, otherwise: ReadingDefaults.TTS_PITCH)
    }

    /// `normal × rate(value)`, clamped into `minimum...maximum` (AVFoundation's
    /// `AVSpeechUtteranceDefaultSpeechRate`, `…MinimumSpeechRate`, `…MaximumSpeechRate`), so ×1 is
    /// the system's normal speed.
    public static func utteranceRate(_ value: Float, normal: Float, minimum: Float, maximum: Float) -> Float {
        min(max(normal * rate(value), minimum), maximum)
    }

    private static func clamp(_ value: Float, into range: ClosedRange<Float>, otherwise fallback: Float) -> Float {
        guard value.isFinite else { return fallback }
        return min(max(value, range.lowerBound), range.upperBound)
    }
}

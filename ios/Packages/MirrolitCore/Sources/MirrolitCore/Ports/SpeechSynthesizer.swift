import Foundation

/// What a `speak` did.
public enum SpeechOutcome: Equatable, Sendable {
    /// Speaking now; whatever was speaking was cut first.
    case speaking
    /// No voice for the language: nothing is spoken; whatever was speaking was cut.
    case noVoice
    /// The text is blank after Kotlin's `trim()`: nothing happened (the speech running goes on).
    case blank
}

/// On-device speech (SpeechSynthesizer.kt without `setRate` / `setPitch` / `shutdown`: the rate and
/// pitch live in `ReadingPreferences` and are read at every `speak`; nothing shuts the engine down).
@MainActor
public protocol SpeechSynthesizer: AnyObject {
    /// Speaks `text`, trimmed as Kotlin's `trim()`, in a voice for `languageCode` (a BCP-47 tag:
    /// "de", "pt-BR"), at the stored rate and pitch, after cutting any speech (Android QUEUE_FLUSH).
    /// Never in another language's voice.
    func speak(_ text: String, languageCode: String) -> SpeechOutcome
    /// Cuts any speech now; nothing when silent.
    func stop()
}

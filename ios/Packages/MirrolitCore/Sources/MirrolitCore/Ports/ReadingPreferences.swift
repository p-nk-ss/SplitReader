import Foundation

/// `ReadingPreferences.kt`: the reader's place, progress, excerpt and "finished" mark for each book,
/// the global reading appearance, the chosen translator, the language choices and the read-aloud
/// rate and pitch. Synchronous, as on Android.
public protocol ReadingPreferences: Sendable {
    /// The reading appearance now (Kotlin: `appearance.value`), sanitized.
    var appearance: ReadingAppearance { get }
    /// The appearance now first, then each change once (Kotlin: collecting the `appearance` StateFlow).
    func appearanceUpdates() -> AsyncStream<ReadingAppearance>
    /// Stores `transform(appearance)`, sanitized, and publishes it to every `appearanceUpdates`
    /// stream; nothing is written or published when it equals the current value. Serialized.
    func updateAppearance(_ transform: @Sendable (ReadingAppearance) -> ReadingAppearance)

    /// Persists `position` as `bookUri`'s place.
    func saveReadingPosition(_ bookUri: String, _ position: ReadingPosition)
    /// `bookUri`'s saved Reading position; `ReadingPosition.START` if it was never read.
    func getReadingPosition(_ bookUri: String) -> ReadingPosition
    /// `bookUri`'s reading progress (`Book.progressAt`), saved with the position for the Library cards.
    func saveProgress(_ bookUri: String, _ progress: Float)
    /// Nil for a book whose progress was never saved: callers fall back.
    func getProgress(_ bookUri: String) -> Float?
    func saveExcerpt(_ bookUri: String, _ excerpt: String)
    func getExcerpt(_ bookUri: String) -> String?
    func markFinished(_ bookUri: String)
    func isFinished(_ bookUri: String) -> Bool
    /// Forgets everything stored for `bookUri` (its source language included), so the same file imported again starts as a new book.
    func forgetBook(_ bookUri: String)

    // The chosen translator. Only `TranslatorSettings` writes it.

    /// The reader's chosen translator; nil when none was chosen or the stored name is not a
    /// provider this app has (such a name is left as it is).
    func getTranslatorProvider() -> TranslationProvider?
    func setTranslatorProvider(_ provider: TranslationProvider)
    /// Removes the choice: the default applies again.
    func clearTranslatorProvider()

    // Languages.

    /// The language translations are made into; English until one is chosen or when the stored
    /// code is not a language this app has.
    func getTargetLanguage() -> Language
    func setTargetLanguage(_ language: Language)
    /// The language the user chose for `bookUri`'s text; nil when none was chosen or the stored
    /// code is not a language this app has.
    func getSourceLanguage(_ bookUri: String) -> Language?
    /// Nil clears the choice.
    func setSourceLanguage(_ bookUri: String, _ language: Language?)

    // Read aloud (global, not per book; ReadingPreferences.kt:58-61).

    /// Stores `rate` as given (callers clamp through `SpeechTuning`, as Android's Settings does).
    func saveTtsRate(_ rate: Float)
    /// The stored rate, unclamped (a stored NaN is returned as it is: `SpeechTuning` turns it into
    /// the default); `ReadingDefaults.TTS_RATE` when absent or not a number.
    func getTtsRate() -> Float
    /// Stores `pitch` as given (callers clamp through `SpeechTuning`).
    func saveTtsPitch(_ pitch: Float)
    /// The stored pitch, unclamped (a stored NaN is returned as it is: `SpeechTuning` turns it into
    /// the default); `ReadingDefaults.TTS_PITCH` when absent or not a number.
    func getTtsPitch() -> Float
}

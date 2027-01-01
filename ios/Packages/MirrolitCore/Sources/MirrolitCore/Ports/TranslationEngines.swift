import Foundation

/// One translation engine (`domain/translator/TranslationProviderApi.kt`). `supports`, `prepare`
/// and `readiness` have Android's defaults in the extension below.
public protocol TranslationProviderApi: Sendable {
    var id: TranslationProvider { get }
    /// Usable now: a key provider has its key; a keyless engine runs.
    func isConfigured() -> Bool
    /// Can translate `source` → `target`.
    func supports(_ source: Language, _ target: Language) -> Bool
    /// Gets an on-device engine ready for the pair (downloads its models), reporting progress 0…1.
    func prepare(_ source: Language, _ target: Language) -> AsyncThrowingStream<Float, any Error>
    func translate(_ text: String, _ source: Language, _ target: Language) async throws -> String
    /// Whether the pair can be translated now, without downloading anything.
    func readiness(_ source: Language, _ target: Language) async -> PairReadiness
}

extension TranslationProviderApi {
    public func supports(_ source: Language, _ target: Language) -> Bool { true }

    public func prepare(_ source: Language, _ target: Language) -> AsyncThrowingStream<Float, any Error> {
        AsyncThrowingStream { $0.finish() }
    }

    public func readiness(_ source: Language, _ target: Language) async -> PairReadiness { .installed }
}

/// Offline HQ's packs on disk (`domain/translator/OfflineModelStore.kt`).
public protocol OfflineModelStore: Sendable {
    func isInstalled(_ pair: ModelPair) -> Bool
    /// Downloads the pack if needed: progress 0…1, finishing when the pack is installed.
    func ensure(_ pair: ModelPair) -> AsyncThrowingStream<Float, any Error>
    func delete(_ pair: ModelPair) async
    /// The installed packs now, then after every change.
    func installed() -> AsyncStream<[InstalledPack]>
}

/// The language of a text (`domain/LanguageDetector.kt`): its BCP-47 tag as identified ("de", "fi",
/// "zh-Hant", "hi-Latn"), whether or not the app can translate it; nil when the detector cannot
/// tell or fails. Whether that is a supported language is `SourceDetection.fromTag`'s job.
public protocol LanguageDetector: Sendable {
    func identify(_ text: String) async -> String?
    /// Like `identify`, but nil unless the detector is sure: for single paragraphs, where a wrong
    /// answer would show a paragraph untranslated or translate it from the wrong language.
    func identifyConfident(_ text: String) async -> String?
}

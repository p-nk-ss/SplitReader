import Foundation
import MirrolitCore
import Synchronization

/// Apple's translation, behind a seam so the provider can be tested without it (the engine does not
/// run in the simulator). The real one is `AppleTranslationBackend`.
public protocol SystemTranslationBackend: Sendable {
    /// The app's languages the system translates at all (one cheap query).
    func supportedLanguages() async -> Set<Language>
    /// What the system says about the pair now, `.noAnswer` when it does not say in time. Never shows UI
    /// and never downloads.
    func status(_ source: Language, _ target: Language) async -> PairReadiness
    /// Throws SystemLanguagesNotInstalledError or SystemTranslationUnavailableError.
    func translate(_ text: String, _ source: Language, _ target: Language) async throws -> String
}

/// System (Apple), the second on-device engine (iOS only; "Differs from Android" 1–3): a choice only,
/// never a default or a fallback. `supports` and `isConfigured` answer from the languages the last
/// `refresh` read (nothing before the first); readiness is asked of the app's one `SystemLanguages`. It never downloads — `prepare`
/// finishes at once — and translates a paragraph whole.
public final class SystemTranslationProvider: TranslationProviderApi {
    public let id: TranslationProvider = .system
    private let backend: any SystemTranslationBackend
    private let systemLanguages: SystemLanguages
    /// How long `refresh` waits for the system's languages before keeping the snapshot it has.
    static let refreshDeadline: Duration = .seconds(10)

    private let languages = Mutex<Set<Language>>([])
    private let sleep: DeadlineSleep

    /// `languages`: the app's one owner of the pairs' readiness, over the same `backend`.
    public convenience init(backend: any SystemTranslationBackend, languages: SystemLanguages) {
        self.init(backend: backend, languages: languages, sleep: taskSleep)
    }

    init(backend: any SystemTranslationBackend, languages: SystemLanguages, sleep: @escaping DeadlineSleep) {
        self.backend = backend
        systemLanguages = languages
        self.sleep = sleep
    }

    /// Reads the system's languages once; `supports` and `isConfigured` answer from them until the
    /// next refresh. Until it returns, the previous snapshot stands; when the system does not answer
    /// within `refreshDeadline` it stays (a late answer is dropped).
    public func refresh() async {
        let backend = self.backend
        guard let supported = await firstWithin(Self.refreshDeadline, sleep: sleep, { await backend.supportedLanguages() }) else {
            return
        }
        languages.withLock { $0 = supported }
    }

    public func isConfigured() -> Bool {
        languages.withLock { $0.count >= 2 }
    }

    public func supports(_ source: Language, _ target: Language) -> Bool {
        source != target && languages.withLock { $0.contains(source) && $0.contains(target) }
    }

    public func prepare(_ source: Language, _ target: Language) -> AsyncThrowingStream<Float, any Error> {
        AsyncThrowingStream { $0.finish() }
    }

    public func readiness(_ source: Language, _ target: Language) async -> PairReadiness {
        await systemLanguages.readiness(LanguagePair(source, target))
    }

    public func translate(_ text: String, _ source: Language, _ target: Language) async throws -> String {
        try await backend.translate(text, source, target)
    }
}

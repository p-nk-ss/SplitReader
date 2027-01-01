import Foundation
import MirrolitCore
import Synchronization
import Translation

/// `SystemTranslationBackend` on Apple's Translation framework, with no UI: sessions made with
/// `TranslationSession(installedSource:target:)`, which can never download or prompt; readiness from
/// `LanguageAvailability.status(from:to:)`, a silent query. Apple's default strategy is left alone.
/// Downloads are iOS's own sheet, hosted by the app (not here).
///
/// Before iOS 26 / macOS 26 (the package's macOS floor is 15) nothing is supported and every
/// translate throws `SystemTranslationUnavailableError`. In the simulator the system answers every
/// pair "unsupported" and translate fails: this backend is exercised only on a Mac or a device.
public struct AppleTranslationBackend: SystemTranslationBackend {
    /// How long one translation may run before its caller gets `SystemTranslationUnavailableError`
    /// and its session is abandoned (counted from when it starts, not from when it was queued).
    static let translateDeadline: Duration = .seconds(60)
    /// How long the system's language list may take before the caller goes on without it.
    static let listDeadline: Duration = .seconds(10)
    /// How long a failed translation waits for the status it is explained with.
    static let failureStatusDeadline: Duration = .seconds(2)

    private let cache = SystemListCache()
    /// Every `TranslationSession` lives in this queue's serving task (nil before iOS 26 / macOS 26). An
    /// abandoned call may still run in its own session beside a new one: Apple documents a session per
    /// pair and no limit on how many there are.
    private let queue: SerialSessionQueue<SessionKey, TranslationSession>?

    private struct SessionKey: Hashable, Sendable {
        let source: Locale.Language
        let target: Locale.Language
    }

    public init() {
        if #available(iOS 26.0, macOS 26.0, *) {
            queue = SerialSessionQueue(
                deadline: Self.translateDeadline,
                make: { TranslationSession(installedSource: $0.source, target: $0.target) },
                run: { session, text in try await session.translate(text).targetText })
        } else {
            queue = nil
        }
    }

    public func supportedLanguages() async -> Set<Language> {
        guard #available(iOS 26.0, macOS 26.0, *) else { return [] }
        let list = await Self.systemList()
        cache.list.withLock { $0 = list }
        return Set(list.compactMap(Self.language(of:)))
    }

    public func status(_ source: Language, _ target: Language) async -> PairReadiness {
        guard #available(iOS 26.0, macOS 26.0, *) else { return .unsupported }
        let list = await knownList()
        return await Self.liveStatus(SessionKey(source: Self.locale(for: source, in: list), target: Self.locale(for: target, in: list)))
    }

    private static func liveStatus(_ key: SessionKey, within limit: Duration = listDeadline) async -> PairReadiness {
        await boundedStatus(within: limit) {
            pairStatus(await LanguageAvailability().status(from: key.source, to: key.target))
        }
    }

    /// `query`'s answer, or `.noAnswer` when it has not come within `limit` (never a segment left
    /// "Translating…" for ever; the reader is told that it took too long).
    static func boundedStatus(
        within limit: Duration = listDeadline, sleep: @escaping DeadlineSleep = taskSleep, _ query: @escaping @Sendable () async -> PairReadiness
    ) async -> PairReadiness {
        await firstWithin(limit, sleep: sleep, query) ?? .noAnswer
    }

    public func translate(_ text: String, _ source: Language, _ target: Language) async throws -> String {
        guard #available(iOS 26.0, macOS 26.0, *), let queue else { throw SystemTranslationUnavailableError() }
        let began = ContinuousClock.now
        let list = await knownList()
        let key = SessionKey(source: Self.locale(for: source, in: list), target: Self.locale(for: target, in: list))
        do {
            try Task.checkCancellation()
            let translated = try await queue.perform(text, key: key)
            try Task.checkCancellation()
            return translated
        } catch {
            if let unchanged = Self.unchanged(text, after: error, cancelled: Task.isCancelled) { return unchanged }
            throw await Self.explained(
                error, source, target, locales: "\(key.source.maximalIdentifier)>\(key.target.maximalIdentifier)",
                after: ContinuousClock.now - began, cancelled: { Task.isCancelled },
                status: { await Self.liveStatus(key, within: Self.failureStatusDeadline) }, log: SystemTranslationLog.failure)
        }
    }

    /// The system's list as last read; read now (within `listDeadline`) when nothing has read it.
    /// Without an answer the plain codes are used, and the list is asked again next time.
    private func knownList() async -> [Locale.Language] {
        if let list = cache.list.withLock({ $0 }) { return list }
        guard let list = await firstWithin(Self.listDeadline, sleep: taskSleep, { await Self.systemList() }) else {
            return []
        }
        cache.list.withLock { $0 = list }
        return list
    }

    private static func systemList() async -> [Locale.Language] {
        await LanguageAvailability().supportedLanguages
    }

    // MARK: Mapping (pure; tested with constructed values)

    /// The app's language for one of the system's: by language code; Chinese only in its simplified
    /// script (the system lists it as "zh", Traditional as "zh-TW"). Nil for a language the app lacks.
    /// A regional variant ("en-GB", "ar-AE") is its language.
    static func language(of locale: Locale.Language) -> Language? {
        guard let code = locale.languageCode?.identifier else { return nil }
        if code == "zh" {
            let script = locale.script ?? Locale.Language(identifier: locale.maximalIdentifier).script
            return script == .hanSimplified ? .chinese : nil
        }
        return Language.fromCodeOrNull(code)
    }

    /// The system's own entry for `language` (the one written as its bare code when there is one, so
    /// "en" over "en-GB"; else the first, so "ar-AE"); when the list has none, the plain code
    /// ("zh-Hans" for Chinese), which the framework matches itself.
    static func locale(for language: Language, in supported: [Locale.Language]) -> Locale.Language {
        let matching = supported.filter { Self.language(of: $0) == language }
        return matching.first { $0.minimalIdentifier == language.code }
            ?? matching.first
            ?? Locale.Language(identifier: language == .chinese ? "zh-Hans" : language.code)
    }

    static func pairStatus(_ status: LanguageAvailability.Status) -> PairReadiness {
        switch status {
        case .installed: .installed
        case .supported: .missing
        case .unsupported: .unsupported
        @unknown default: .unsupported
        }
    }

    /// `text` itself when Apple found nothing to translate in it (a scene break, a bare number, a
    /// blank paragraph): shown as it is, not as a failure. Nil for any other error, and for any
    /// error of a cancelled task.
    static func unchanged(_ text: String, after error: any Error, cancelled: Bool) -> String? {
        if cancelled || error is CancellationError { return nil }
        if #available(iOS 26.0, macOS 26.0, *), TranslationError.nothingToTranslate ~= error { return text }
        return nil
    }

    /// What `translate` throws for `error`: the system is asked for the pair's status at that moment, and
    /// Apple's own error goes to `log` with it. A cancelled task's error is only its cancellation: no
    /// question, no line.
    static func explained(
        _ error: any Error, _ source: Language, _ target: Language, locales: String, after: Duration,
        cancelled: () -> Bool, status: () async -> PairReadiness, log: (String) -> Void
    ) async -> any Error {
        if cancelled() { return CancellationError() }
        let now = await status()
        log(SystemTranslationLog.failureLine(error, source, target, locales: locales, status: now, after: after))
        return mapped(error, source, target, status: now, cancelled: cancelled())
    }

    /// The only errors that leave this backend: `CancellationError` for a cancelled task;
    /// `SystemLanguagesNotInstalledError` for any failure while the system says the languages are not
    /// downloaded; else `SystemTranslationUnavailableError` with its reason: the pair unsupported (by
    /// Apple's error or by `status`), timed out, or Apple's error by its short code (`translate` asks
    /// `unchanged` first, so `nothingToTranslate` is no error). Apple's `notInstalled` alone is no missing
    /// download: it comes for installed languages too, and is then a failure a Retry may cure.
    /// `status`: what the system said about the pair right after the failure.
    static func mapped(
        _ error: any Error, _ source: Language, _ target: Language, status: PairReadiness, cancelled: Bool
    ) -> any Error {
        if cancelled { return CancellationError() }
        let name = SystemTranslationLog.translationCase(error)
        if status == .missing {
            return SystemLanguagesNotInstalledError(source: source, target: target)
        }
        if status == .unsupported || name?.hasPrefix("unsupported") == true {
            return SystemTranslationUnavailableError(.pairUnsupported(source, target))
        }
        if let own = error as? SystemTranslationUnavailableError { return own }
        return SystemTranslationUnavailableError(.failed(code: SystemTranslationLog.code(error)))
    }
}

/// The system's language list as last read; the app's languages are mapped through it.
private final class SystemListCache: Sendable {
    let list = Mutex<[Locale.Language]?>(nil)
}

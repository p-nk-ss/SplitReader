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
    private let sessions = AppleTranslationSessions()

    public init() {}

    public func supportedLanguages() async -> Set<Language> {
        guard #available(iOS 26.0, macOS 26.0, *) else { return [] }
        let list = await Self.systemList()
        sessions.supported.withLock { $0 = list }
        return Set(list.compactMap(Self.language(of:)))
    }

    public func status(_ source: Language, _ target: Language) async -> SystemPairStatus {
        guard #available(iOS 26.0, macOS 26.0, *) else { return .unsupported }
        let list = await knownList()
        let status = await LanguageAvailability().status(
            from: Self.locale(for: source, in: list), to: Self.locale(for: target, in: list))
        return Self.pairStatus(status)
    }

    public func translate(_ text: String, _ source: Language, _ target: Language) async throws -> String {
        guard #available(iOS 26.0, macOS 26.0, *) else { throw SystemTranslationUnavailableError() }
        do {
            try Task.checkCancellation()
            let list = await knownList()
            let translated = try await sessions.translate(
                text, source, target,
                from: Self.locale(for: source, in: list), to: Self.locale(for: target, in: list))
            try Task.checkCancellation()
            return translated
        } catch {
            throw Self.mapped(error, source, target, cancelled: Task.isCancelled)
        }
    }

    /// The system's list as last read (read once when nothing has read it yet).
    private func knownList() async -> [Locale.Language] {
        if let list = sessions.supported.withLock({ $0 }) { return list }
        let list = await Self.systemList()
        sessions.supported.withLock { $0 = list }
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

    static func pairStatus(_ status: LanguageAvailability.Status) -> SystemPairStatus {
        switch status {
        case .installed: .installed
        case .supported: .supported
        case .unsupported: .unsupported
        @unknown default: .unsupported
        }
    }

    /// The only errors that leave this backend: `CancellationError` for a cancelled task,
    /// `SystemLanguagesNotInstalledError` for `TranslationError.notInstalled`, and
    /// `SystemTranslationUnavailableError` for anything else.
    static func mapped(_ error: any Error, _ source: Language, _ target: Language, cancelled: Bool) -> any Error {
        if cancelled || error is CancellationError { return CancellationError() }
        if #available(iOS 26.0, macOS 26.0, *), TranslationError.notInstalled ~= error {
            return SystemLanguagesNotInstalledError(source: source, target: target)
        }
        return SystemTranslationUnavailableError()
    }
}

/// Owns every `TranslationSession`: one task, which keeps them as its own locals and takes
/// translations from a queue one at a time, in the order asked (concurrent calls on one session are
/// not known to be safe, Apple notes A4). A session is never handed to anyone else: it is not
/// `Sendable`, and Apple's `translate` is nonisolated, so an actor could not call it on a session it
/// stores. One session per pair, made on first use, dropped after any error.
final class AppleTranslationSessions: Sendable {
    /// The system's list as last read; the app's languages are mapped through it.
    let supported = Mutex<[Locale.Language]?>(nil)
    private let jobs: AsyncStream<Job>.Continuation

    private struct Pair: Hashable, Sendable {
        let source: Language
        let target: Language
    }

    /// Set when the caller's task is cancelled: a job not yet started is then skipped.
    private final class Caller: Sendable {
        private let cancelled = Mutex(false)
        func cancel() { cancelled.withLock { $0 = true } }
        var isCancelled: Bool { cancelled.withLock { $0 } }
    }

    private struct Job: Sendable {
        let text: String
        let pair: Pair
        let source: Locale.Language
        let target: Locale.Language
        let caller: Caller
        let reply: CheckedContinuation<String, any Error>
    }

    init() {
        let (stream, jobs) = AsyncStream<Job>.makeStream()
        self.jobs = jobs
        if #available(iOS 26.0, macOS 26.0, *) {
            Task { await Self.serve(stream) }
        } else {
            jobs.finish()
        }
    }

    deinit {
        // The task ends after the jobs already queued.
        jobs.finish()
    }

    /// Apple's own errors come back unmapped (the backend maps them).
    func translate(
        _ text: String, _ source: Language, _ target: Language,
        from sourceLocale: Locale.Language, to targetLocale: Locale.Language
    ) async throws -> String {
        let caller = Caller()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { reply in
                let job = Job(text: text, pair: Pair(source: source, target: target),
                              source: sourceLocale, target: targetLocale, caller: caller, reply: reply)
                if case .terminated = jobs.yield(job) {
                    reply.resume(throwing: SystemTranslationUnavailableError())
                }
            }
        } onCancel: {
            caller.cancel()
        }
    }

    @available(iOS 26.0, macOS 26.0, *)
    private static func serve(_ jobs: AsyncStream<Job>) async {
        var sessions: [Pair: TranslationSession] = [:]
        for await job in jobs {
            if job.caller.isCancelled {
                job.reply.resume(throwing: CancellationError())
                continue
            }
            let session = sessions[job.pair] ?? TranslationSession(installedSource: job.source, target: job.target)
            sessions[job.pair] = session
            do {
                job.reply.resume(returning: try await session.translate(job.text).targetText)
            } catch {
                sessions[job.pair] = nil
                job.reply.resume(throwing: error)
            }
        }
    }
}

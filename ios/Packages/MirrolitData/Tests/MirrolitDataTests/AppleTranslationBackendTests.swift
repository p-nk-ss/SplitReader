import Foundation
import MirrolitCore
import Synchronization
import Testing
import Translation
@testable import MirrolitData

/// The real System backend's pure parts, with constructed values (Apple notes A2–A3): the language
/// mapping, the status mapping and the error mapping. The engine itself does not run in the
/// simulator; `AppleTranslationBackendSmokeTests` touches it on a Mac.
struct AppleTranslationBackendMappingTests {
    /// The traditional-model list observed on macOS 26.2 and in the iOS 26.5 simulator (A2).
    private static let observed = ["ar-AE", "de", "en", "en-GB", "es", "fr", "hi", "id", "it", "ja", "ko", "nl",
                                   "pl", "pt", "ru", "th", "tr", "uk", "vi", "zh", "zh-TW"]

    private static func list(_ identifiers: [String]) -> [Locale.Language] {
        identifiers.map { Locale.Language(identifier: $0) }
    }

    @Test("a system language maps to the app's by its code; Chinese only when simplified",
          arguments: [
              ("en", Language?.some(.english)), ("en-GB", .english), ("en-US", .english), ("en-AU", .english),
              ("ar-AE", .arabic), ("pt", .portuguese), ("pt-BR", .portuguese), ("pt-PT", .portuguese),
              ("uk", .ukrainian), ("de-CH", .german), ("sv", .swedish),
              ("zh", .chinese), ("zh-Hans", .chinese), ("zh-Hans-CN", .chinese), ("zh-CN", .chinese),
              ("zh-TW", nil), ("zh-Hant", nil), ("zh-HK", nil),
              ("nb", nil), ("da", nil), ("id", nil), ("th", nil), ("vi", nil), ("yue", nil),
          ])
    func languageOf(_ identifier: String, _ expected: Language?) {
        #expect(AppleTranslationBackend.language(of: Locale.Language(identifier: identifier)) == expected)
    }

    @Test("the observed list gives 16 of the app's languages, one English and one Chinese")
    func observedList() {
        let mapped = Self.list(Self.observed).compactMap(AppleTranslationBackend.language(of:))
        #expect(Set(mapped) == [.arabic, .german, .english, .spanish, .french, .hindi, .italian, .japanese,
                                .korean, .dutch, .polish, .portuguese, .russian, .turkish, .ukrainian, .chinese])
        #expect(mapped.filter { $0 == .english }.count == 2)  // en and en-GB, both English
        #expect(mapped.filter { $0 == .chinese }.count == 1)  // zh only; zh-TW is dropped
    }

    @Test("an app language goes to the system's own entry: its bare code first, else the first variant",
          arguments: [
              (Language.english, ["en-GB", "en", "en-AU"], "en"),
              (.english, ["en-GB", "en-AU"], "en-GB"),
              (.arabic, observed, "ar-AE"),
              (.chinese, observed, "zh"),
              (.chinese, ["zh-TW", "zh"], "zh"),
              (.portuguese, ["pt-PT", "pt"], "pt"),
          ])
    func localeFor(_ language: Language, _ identifiers: [String], _ expected: String) {
        #expect(AppleTranslationBackend.locale(for: language, in: Self.list(identifiers)).minimalIdentifier == expected)
    }

    @Test("an app language the list lacks goes as its plain code; Chinese as simplified",
          arguments: [(Language.czech, "cs"), (.swedish, "sv"), (.english, "en")])
    func localeFallback(_ language: Language, _ expected: String) {
        let locale = AppleTranslationBackend.locale(for: language, in: Self.list(["zh-TW", "de"]))
        #expect(locale.minimalIdentifier == expected)
    }

    @Test("Chinese missing from the list goes as zh-Hans, never as the Traditional entry")
    func chineseFallback() {
        let locale = AppleTranslationBackend.locale(for: .chinese, in: Self.list(["zh-TW", "de"]))
        #expect(locale.script == .hanSimplified)
        #expect(locale.maximalIdentifier == "zh-Hans-CN")
    }

    @Test("a translation may run 60 s from its start; the language list may take 10 s (controller's ruling)")
    func deadlines() {
        #expect(AppleTranslationBackend.translateDeadline == .seconds(60))
        #expect(AppleTranslationBackend.listDeadline == .seconds(10))
    }

    @Test("Apple's three statuses map one to one")
    func statuses() {
        #expect(AppleTranslationBackend.pairStatus(.installed) == .installed)
        #expect(AppleTranslationBackend.pairStatus(.supported) == .supported)
        #expect(AppleTranslationBackend.pairStatus(.unsupported) == .unsupported)
    }

    @available(iOS 26.0, macOS 26.0, *)
    @Test("TranslationError.notInstalled becomes SystemLanguagesNotInstalledError for the pair asked")
    func notInstalled() {
        let mapped = AppleTranslationBackend.mapped(TranslationError.notInstalled, .english, .japanese, cancelled: false)
        #expect(mapped as? SystemLanguagesNotInstalledError == SystemLanguagesNotInstalledError(source: .english, target: .japanese))
    }

    @available(iOS 26.0, macOS 26.0, *)
    @Test("every other TranslationError becomes SystemTranslationUnavailableError",
          arguments: [TranslationError.unsupportedSourceLanguage, .unsupportedTargetLanguage, .unsupportedLanguagePairing,
                      .unableToIdentifyLanguage, .alreadyCancelled, .internalError])
    func otherTranslationErrors(_ error: TranslationError) {
        let mapped = AppleTranslationBackend.mapped(error, .english, .japanese, cancelled: false)
        #expect(mapped is SystemTranslationUnavailableError)
        #expect(AppleTranslationBackend.unchanged("* * *", after: error, cancelled: false) == nil)
    }

    /// Final review M4: a scene break ("* * *"), a bare number or a blank paragraph may be "nothing to
    /// translate" for Apple; it is shown as it is, never as "System translation isn't available".
    @available(iOS 26.0, macOS 26.0, *)
    @Test("TranslationError.nothingToTranslate gives the text back unchanged, unless the task was cancelled")
    func nothingToTranslate() {
        #expect(AppleTranslationBackend.unchanged("* * *", after: TranslationError.nothingToTranslate, cancelled: false) == "* * *")
        #expect(AppleTranslationBackend.unchanged(" ", after: TranslationError.nothingToTranslate, cancelled: false) == " ")
        #expect(AppleTranslationBackend.unchanged("* * *", after: TranslationError.nothingToTranslate, cancelled: true) == nil)
        #expect(AppleTranslationBackend.unchanged("* * *", after: URLError(.timedOut), cancelled: false) == nil)
    }

    /// Final review M1: every System segment starts with a status query; one that never answers
    /// must not leave "Translating…" for ever. Past the list's deadline it reads as unsupported.
    @Test("a status query that does not answer within the list deadline reads as unsupported")
    func statusTimeLimit() async {
        let never = ReachGate()
        let asked = Mutex<[Duration]>([])
        let late = await AppleTranslationBackend.boundedStatus(
            sleep: { limit in asked.withLock { $0.append(limit) } },  // the limit passes at once
            { await never.reach(); return .installed })
        #expect(late == .unsupported)
        #expect(asked.withLock { $0 } == [AppleTranslationBackend.listDeadline])
        never.open()

        let prompt = await AppleTranslationBackend.boundedStatus(
            sleep: { _ in try await Task.sleep(for: .seconds(3600)) },  // the limit never passes
            { .installed })
        #expect(prompt == .installed)
    }

    @Test("any other error (transport-like, Cocoa, a raw domain error) becomes SystemTranslationUnavailableError",
          arguments: [URLError(.notConnectedToInternet) as any Error,
                      CocoaError(.userCancelled),
                      NSError(domain: "TranslationErrorDomain", code: 16),
                      TranslationHTTPError(status: 500, reason: "Internal Server Error"),
                      SystemLanguagesNotInstalledError(source: .german, target: .french)])
    func otherErrors(_ error: any Error) {
        let mapped = AppleTranslationBackend.mapped(error, .english, .japanese, cancelled: false)
        #expect(mapped is SystemTranslationUnavailableError)
    }

    @Test("a CancellationError stays one")
    func cancellation() {
        #expect(AppleTranslationBackend.mapped(CancellationError(), .english, .german, cancelled: false) is CancellationError)
    }

    @Test("any error of a cancelled task becomes CancellationError")
    func cancelledTask() {
        #expect(AppleTranslationBackend.mapped(URLError(.timedOut), .english, .german, cancelled: true) is CancellationError)
    }
}

#if os(macOS)
/// The real backend on this Mac: only what holds on any Mac (no packs needed), with no UI and no
/// download — `status`, `supportedLanguages`, and a translate for a pair the system never supports.
/// Each step must answer within 10 s. Not built for the simulator, where the engine does not run (A5).
struct AppleTranslationBackendSmokeTests {
    private struct TimedOut: Error {}

    /// Resumes the waiting caller once: with the body's value, or `TimedOut` after `seconds`.
    private final class Race<T: Sendable>: Sendable {
        private let waiting = Mutex<CheckedContinuation<T, any Error>?>(nil)
        func start(_ continuation: CheckedContinuation<T, any Error>) { waiting.withLock { $0 = continuation } }
        func finish(_ result: Result<T, any Error>) { waiting.withLock { $0.take() }?.resume(with: result) }
    }

    private func within<T: Sendable>(_ seconds: Int, _ body: @escaping @Sendable () async -> T) async throws -> T {
        let race = Race<T>()
        return try await withCheckedThrowingContinuation { continuation in
            race.start(continuation)
            Task { race.finish(.success(await body())) }
            Task {
                try? await Task.sleep(for: .seconds(seconds))
                race.finish(.failure(TimedOut()))
            }
        }
    }

    @Test("en→en: unsupported, and translate throws SystemTranslationUnavailableError, each within 10 s",
          .timeLimit(.minutes(1)))
    func smoke() async throws {
        let backend = AppleTranslationBackend()

        _ = try await within(10) { await backend.supportedLanguages() }

        let status = try await within(10) { await backend.status(.english, .english) }
        #expect(status == .unsupported)

        let failure = try await within(10) { () async -> (any Error)? in
            do {
                _ = try await backend.translate("Hello, world.", .english, .english)
                return nil
            } catch {
                return error
            }
        }
        #expect(failure is SystemTranslationUnavailableError, "\(String(describing: failure))")
    }
}
#endif

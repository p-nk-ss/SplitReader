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
        #expect(AppleTranslationBackend.pairStatus(.supported) == .missing)
        #expect(AppleTranslationBackend.pairStatus(.unsupported) == .unsupported)
    }

    @available(iOS 26.0, macOS 26.0, *)
    @Test("Apple's notInstalled is a missing download only when the system says so; installed or silent, a Retry may cure it; unsupported stays unsupported")
    func notInstalled() {
        func mapped(_ status: PairReadiness) -> any Error {
            AppleTranslationBackend.mapped(TranslationError.notInstalled, .english, .japanese, status: status, cancelled: false)
        }
        #expect(mapped(.missing) as? SystemLanguagesNotInstalledError == .init(source: .english, target: .japanese))
        for status in [PairReadiness.installed, .noAnswer] {
            #expect(mapped(status) as? SystemTranslationUnavailableError == .init(.failed(code: "notInstalled")), "\(status)")
        }
        #expect(mapped(.unsupported) as? SystemTranslationUnavailableError == .init(.pairUnsupported(.english, .japanese)))
    }

    @available(iOS 26.0, macOS 26.0, *)
    @Test("every other TranslationError keeps its name for the reader; the unsupported ones say the pair is not supported",
          arguments: [
              (TranslationError.unsupportedSourceLanguage, SystemTranslationUnavailableError.Reason.pairUnsupported(.english, .japanese)),
              (.unsupportedTargetLanguage, .pairUnsupported(.english, .japanese)),
              (.unsupportedLanguagePairing, .pairUnsupported(.english, .japanese)),
              (.unableToIdentifyLanguage, .failed(code: "unableToIdentifyLanguage")),
              (.alreadyCancelled, .failed(code: "alreadyCancelled")), (.internalError, .failed(code: "internalError")),
          ])
    func otherTranslationErrors(_ error: TranslationError, _ reason: SystemTranslationUnavailableError.Reason) {
        let mapped = AppleTranslationBackend.mapped(error, .english, .japanese, status: .installed, cancelled: false)
        #expect(mapped as? SystemTranslationUnavailableError == SystemTranslationUnavailableError(reason))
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
    /// must not leave "Translating…" for ever. Past the list's deadline it is `.noAnswer`: a system busy
    /// installing languages has not said that it lacks the pair (2026-12-31).
    @Test("a status query that does not answer within the list deadline is no answer, never \"unsupported\"")
    func statusTimeLimit() async {
        let never = ReachGate()
        let asked = Mutex<[Duration]>([])
        let late = await AppleTranslationBackend.boundedStatus(
            sleep: { limit in asked.withLock { $0.append(limit) } },  // the limit passes at once
            { await never.reach(); return .installed })
        #expect(late == .noAnswer)
        #expect(asked.withLock { $0 } == [AppleTranslationBackend.listDeadline])
        never.open()

        let prompt = await AppleTranslationBackend.boundedStatus(
            sleep: { _ in await untilCancelled(orAfter: 3600); throw CancellationError() },  // the limit never passes
            { .installed })
        #expect(prompt == .installed)
    }

    /// Errors with the short code each gives the reader.
    private static let otherCodes: [(any Error, String)] = [
        (URLError(.notConnectedToInternet), "NSURL -1009"),
        (CocoaError(.userCancelled), "NSCocoa 3072"),
        (NSError(domain: "TranslationErrorDomain", code: 16), "Translation 16"),
        (NSError(domain: "com.example.engine", code: 4), "engine 4"),
        (CancellationError(), "cancelled"),  // Apple's own, the reader's task still running
    ]

    @Test("any other error (transport-like, Cocoa, a raw domain error) keeps a short code, whatever the status says")
    func otherErrors() {
        for (error, code) in Self.otherCodes {
            for status in [PairReadiness.installed, .noAnswer] {
                let mapped = AppleTranslationBackend.mapped(error, .english, .japanese, status: status, cancelled: false)
                #expect(mapped as? SystemTranslationUnavailableError == .init(.failed(code: code)))
            }
        }
    }

    @Test("a failure while the system says the languages are missing, or the pair unsupported, says that")
    func statusDecides() {
        let engine = NSError(domain: "TranslationErrorDomain", code: 16)
        for error in [engine, SystemTranslationUnavailableError(.timedOut)] as [any Error] {
            #expect(AppleTranslationBackend.mapped(error, .english, .japanese, status: .missing, cancelled: false)
                as? SystemLanguagesNotInstalledError == .init(source: .english, target: .japanese))
        }
        #expect(AppleTranslationBackend.mapped(engine, .english, .japanese, status: .unsupported, cancelled: false)
            as? SystemTranslationUnavailableError == .init(.pairUnsupported(.english, .japanese)))
    }

    @Test("the deadline's error stays a time-out")
    func timedOut() {
        let mapped = AppleTranslationBackend.mapped(
            SystemTranslationUnavailableError(.timedOut), .english, .japanese, status: .installed, cancelled: false)
        #expect(mapped as? SystemTranslationUnavailableError == .init(.timedOut))
    }

    @Test("any error of a cancelled task becomes CancellationError")
    func cancelledTask() {
        for error in [URLError(.timedOut), CancellationError()] as [any Error] {
            #expect(AppleTranslationBackend.mapped(error, .english, .german, status: .missing, cancelled: true)
                is CancellationError)
        }
    }

    @Test("a failure asks the status then, and writes one line; a cancelled one asks and writes nothing")
    func explained() async {
        let lines = Mutex<[String]>([])
        let asked = Mutex(0)
        @Sendable func explain(cancelled: Bool) async -> any Error {
            await AppleTranslationBackend.explained(
                NSError(domain: "TranslationErrorDomain", code: 16), .english, .ukrainian, locales: "en>uk",
                after: .milliseconds(420), cancelled: { cancelled },
                status: { asked.withLock { $0 += 1 }; return .installed }, log: { line in lines.withLock { $0.append(line) } })
        }
        #expect(await explain(cancelled: true) is CancellationError)
        #expect(asked.withLock { $0 } == 0)
        #expect(lines.withLock { $0 } == [])

        #expect(await explain(cancelled: false) as? SystemTranslationUnavailableError == .init(.failed(code: "Translation 16")))
        #expect(lines.withLock { $0 } == [
            "translate failed pair=en-uk locales=en>uk status=installed after=0.42s type=NSError error=TranslationErrorDomain#16",
        ])
    }

    @available(iOS 26.0, macOS 26.0, *)
    @Test("the log names the error's type, case, domain and code down to its causes, and never its text")
    func logLines() {
        let secret = "It was a bright cold day"
        let cause = NSError(domain: "EngineDomain", code: 7, userInfo: [NSLocalizedDescriptionKey: secret])
        let error = NSError(domain: "TranslationErrorDomain", code: 16, userInfo: [
            NSLocalizedDescriptionKey: secret, NSLocalizedFailureReasonErrorKey: secret, "sourceText": secret,
            NSUnderlyingErrorKey: cause,
        ])
        let line = SystemTranslationLog.failureLine(
            error, .english, .ukrainian, locales: "en>uk", status: .noAnswer, after: .seconds(61))
        #expect(line == "translate failed pair=en-uk locales=en>uk status=noAnswer after=61.00s type=NSError "
            + "error=TranslationErrorDomain#16 cause=EngineDomain#7")
        #expect(!line.contains("bright"))

        #expect(SystemTranslationLog.failureLine(
            TranslationError.internalError, .english, .ukrainian, locales: "en>uk", status: .installed, after: .zero)
            == "translate failed pair=en-uk locales=en>uk status=installed after=0.00s type=TranslationError "
            + "case=internalError error=Translation.TranslationError#1")
        #expect(SystemTranslationLog.failureLine(
            SystemTranslationUnavailableError(.timedOut), .english, .ukrainian, locales: "en>uk", status: .installed, after: .seconds(60))
            .hasPrefix("translate failed pair=en-uk locales=en>uk status=installed after=60.00s type=SystemTranslationUnavailableError case=timedOut"))
        #expect(SystemTranslationLog.sheetLine(.english, .ukrainian, error: nil) == "download sheet ended pair=en-uk")
        #expect(SystemTranslationLog.sheetLine(.english, .ukrainian, error: CocoaError(.userCancelled))
            == "download sheet ended pair=en-uk type=NSError error=NSCocoaErrorDomain#3072")
        #expect(SystemTranslationLog.statusLine(.missing, .english, .ukrainian, asked: "after the sheet")
            == "status=missing pair=en-uk asked after the sheet")
    }
}

#if os(macOS)
/// The real backend on this Mac: only what holds on any Mac (no packs needed), with no UI and no
/// download — `status`, `supportedLanguages`, and a translate for a pair the system never supports.
/// Each step must answer within 10 s. Not built for the simulator, where the engine does not run (A5).
struct AppleTranslationBackendSmokeTests {
    private struct TimedOut: Error {}

    /// The body's value, or `TimedOut` when it has none within `seconds` (`settled`'s safety net).
    private func within<T: Sendable>(_ seconds: Int, _ body: @escaping @Sendable () async -> T) async throws -> T {
        guard let result = await settled(Task { await body() }, within: seconds) else { throw TimedOut() }
        return result.get()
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
        #expect(failure as? SystemTranslationUnavailableError == .init(.pairUnsupported(.english, .english)),
                "\(String(describing: failure))")
    }
}
#endif

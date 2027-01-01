import Foundation
import MirrolitCore
import OSLog
import Translation

/// What System (Apple) translation did, in the unified log (Console.app: subsystem `io.mirrolit.app`,
/// category `system-translation`): every failure with Apple's own error, the end of iOS's download
/// sheet, and what the system said about a pair then. Never any book text: of an error only its type,
/// case, domain and code are written, never its description or `userInfo`.
public enum SystemTranslationLog {
    public static let subsystem = "io.mirrolit.app"
    public static let category = "system-translation"

    private static let logger = Logger(subsystem: subsystem, category: category)

    static func failure(_ line: String) { logger.error("\(line, privacy: .public)") }
    private static func note(_ line: String) { logger.notice("\(line, privacy: .public)") }

    /// iOS's download sheet for a pair is over: without an error, or with the one it threw.
    public static func sheetEnded(_ source: Language, _ target: Language, error: (any Error)?) {
        note(sheetLine(source, target, error: error))
    }

    /// The system's answer about a pair, and why it was asked: "after the download sheet" (always), "while
    /// waiting" (a new answer only). Written by `SystemLanguages`.
    static func status(_ status: PairReadiness, _ source: Language, _ target: Language, asked: String) {
        note(statusLine(status, source, target, asked: asked))
    }

    // MARK: The lines (pure)

    /// `locales`: the pair as the framework was given it. `after`: since the paragraph was asked,
    /// the wait for the paragraphs before it included.
    static func failureLine(
        _ error: any Error, _ source: Language, _ target: Language, locales: String, status: PairReadiness, after: Duration
    ) -> String {
        let seconds = String(format: "%.2f", after / .seconds(1))
        return "translate failed pair=\(pair(source, target)) locales=\(locales) status=\(status) after=\(seconds)s \(describe(error))"
    }

    static func sheetLine(_ source: Language, _ target: Language, error: (any Error)?) -> String {
        "download sheet ended pair=\(pair(source, target))" + (error.map { " \(describe($0))" } ?? "")
    }

    static func statusLine(_ status: PairReadiness, _ source: Language, _ target: Language, asked: String) -> String {
        "status=\(status) pair=\(pair(source, target)) asked \(asked)"
    }

    /// The short code the reader is shown and can report: Apple's name of the case, else the error's
    /// domain, shortened, and its code ("TranslationErrorDomain" 16 is "Translation 16").
    static func code(_ error: any Error) -> String {
        if error is CancellationError { return "cancelled" }
        if let name = translationCase(error) { return name }
        let bridged = error as NSError
        let last = bridged.domain.split(separator: ".").last.map(String.init) ?? bridged.domain
        let short = ["ErrorDomain", "Error"].first { last.hasSuffix($0) && last != $0 }.map { String(last.dropLast($0.count)) }
        return "\(short ?? last) \(bridged.code)"
    }

    /// The type, case, domain and code of `error` and of what caused it: no text of any of them.
    private static func describe(_ error: any Error) -> String {
        var line = "type=\(type(of: error))"
        if let name = translationCase(error) ?? ownCase(error) { line += " case=\(name)" }
        var bridged = error as NSError
        line += " error=\(bridged.domain)#\(bridged.code)"
        for _ in 0..<3 {
            guard let cause = bridged.userInfo[NSUnderlyingErrorKey] as? NSError else { break }
            line += " cause=\(cause.domain)#\(cause.code)"
            bridged = cause
        }
        return line
    }

    private static func ownCase(_ error: any Error) -> String? {
        switch (error as? SystemTranslationUnavailableError)?.reason {
        case .timedOut: "timedOut"
        case .unavailable: "unavailable"
        case .pairUnsupported, .failed, nil: nil
        }
    }

    /// `TranslationError`'s cases have no public name or code of their own (every one bridges to
    /// code 1): matched one by one.
    static func translationCase(_ error: any Error) -> String? {
        guard #available(iOS 26.0, macOS 26.0, *) else { return nil }
        let cases: [(TranslationError, String)] = [
            (.unsupportedSourceLanguage, "unsupportedSourceLanguage"),
            (.unsupportedTargetLanguage, "unsupportedTargetLanguage"),
            (.unsupportedLanguagePairing, "unsupportedLanguagePairing"),
            (.unableToIdentifyLanguage, "unableToIdentifyLanguage"),
            (.nothingToTranslate, "nothingToTranslate"), (.alreadyCancelled, "alreadyCancelled"),
            (.notInstalled, "notInstalled"), (.internalError, "internalError"),
        ]
        return cases.first { $0.0 ~= error }?.1
    }

    private static func pair(_ source: Language, _ target: Language) -> String { "\(source.code)-\(target.code)" }
}

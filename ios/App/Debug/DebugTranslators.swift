#if DEBUG
import Foundation
import MirrolitCore
import MirrolitData
import Synchronization

// `-debugTranslators` (Debug builds only): every translation engine answers without the network and
// without Apple's Translation framework, so the UI smoke test can drive the picker, the keys and the
// System banner in the simulator. The keys go through the composition's one key store as in
// production, but its items are `DebugKeychainItems`, held in this process's memory: nothing is ever
// written to the Keychain, and the keys are gone when the process ends. Nothing here logs a request,
// a URL or a key.

/// The key store's items under `-debugTranslators`: in memory, for this process only. Never the
/// Keychain (no UI test may write to it).
final class DebugKeychainItems: KeychainItems {
    private let items = Mutex<[String: [String: Data]]>([:])

    func read(service: String, account: String) throws -> Data? {
        items.withLock { $0[service]?[account] }
    }

    func write(service: String, account: String, _ value: Data) throws {
        items.withLock { $0[service, default: [:]][account] = value }
    }

    func delete(service: String, account: String) throws {
        _ = items.withLock { $0[service]?.removeValue(forKey: account) }
    }

    func deleteAll(service: String) throws {
        _ = items.withLock { $0.removeValue(forKey: service) }
    }
}

/// The online engines' transport, answering each engine in that engine's own response format (so its
/// real parsing runs) with the translation `"[<PROVIDER raw value>] <original text>"`. A key engine
/// whose key is `bad` gets a 401. A request for any other host fails as an unreachable host does.
struct DebugTranslationTransport: HTTPTransport {
    /// The key a key engine is refused with (401).
    static let badKey = "bad"

    func send(_ request: URLRequest) async throws -> Data {
        try Task.checkCancellation()
        guard let url = request.url, let host = url.host() else { throw URLError(.unsupportedURL) }
        switch host {
        case "translate.googleapis.com":
            let text = Self.queryValue("q", of: url) ?? ""
            return try Self.json([[[Self.translated(.quickTranslate, text), text, NSNull(), NSNull(), 10]], NSNull(), "en"])
        case "translation.googleapis.com":
            try Self.checkKey(request.value(forHTTPHeaderField: "X-goog-api-key"))
            let text = Self.formValue("q", of: request) ?? ""
            return try Self.json(["data": ["translations": [["translatedText": Self.translated(.googleCloud, text)]]]])
        case "api-free.deepl.com", "api.deepl.com":
            let header = request.value(forHTTPHeaderField: "Authorization") ?? ""
            let prefix = "DeepL-Auth-Key "
            try Self.checkKey(header.hasPrefix(prefix) ? String(header.dropFirst(prefix.count)) : nil)
            let text = Self.formValue("text", of: request) ?? ""
            return try Self.json(["translations": [["detected_source_language": "EN", "text": Self.translated(.deepl, text)]]])
        case "api.cognitive.microsofttranslator.com":
            try Self.checkKey(request.value(forHTTPHeaderField: "Ocp-Apim-Subscription-Key"))
            let items = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [[String: Any]]
            let text = items?.first?["Text"] as? String ?? ""
            let to = Self.queryValue("to", of: url) ?? ""
            return try Self.json([["translations": [["text": Self.translated(.azure, text), "to": to]]]])
        default:
            throw URLError(.cannotFindHost)
        }
    }

    static func translated(_ provider: TranslationProvider, _ text: String) -> String {
        "[\(provider.rawValue)] \(text)"
    }

    /// A missing key or `badKey` is a 401, as the services answer a wrong key.
    private static func checkKey(_ key: String?) throws {
        guard let key, !key.isEmpty, key != badKey else {
            throw TranslationHTTPError(status: 401, reason: "Unauthorized")
        }
    }

    private static func queryValue(_ name: String, of url: URL) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
    }

    /// A field of a form body (`application/x-www-form-urlencoded`, every reserved byte encoded).
    private static func formValue(_ name: String, of request: URLRequest) -> String? {
        let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
        for field in body.split(separator: "&") {
            let parts = field.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, parts[0].removingPercentEncoding == name else { continue }
            return parts[1].removingPercentEncoding
        }
        return nil
    }

    private static func json(_ object: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: object)
    }
}

/// The languages "downloaded" for the debug System engine. iOS's own sheet cannot run under
/// `-debugTranslators`; the download host (Task 7) calls `install` where the sheet would download.
/// Like Apple's, a download is per language: installing en→de makes every pair of English and German
/// installed.
final class DebugSystemDownloads: Sendable {
    /// The app's one instance (the debug backend's and the download host's).
    static let shared = DebugSystemDownloads()

    private let languages = Mutex<Set<Language>>([])

    /// Marks both languages of the pair downloaded in the app's one instance.
    static func install(source: Language, target: Language) {
        shared.markInstalled(source: source, target: target)
    }

    func markInstalled(source: Language, target: Language) {
        languages.withLock { $0.formUnion([source, target]) }
    }

    func isInstalled(_ source: Language, _ target: Language) -> Bool {
        languages.withLock { $0.contains(source) && $0.contains(target) }
    }
}

/// The System engine without Apple's framework: English, German and Russian are supported; a pair of
/// them is "supported, not installed" until `DebugSystemDownloads` has both its languages, then
/// "installed". Translate before that throws `SystemLanguagesNotInstalledError`, after it answers
/// `"[SYSTEM] <text>"`; any other pair is unsupported.
struct DebugSystemBackend: SystemTranslationBackend {
    static let languages: Set<Language> = [.english, .german, .russian]

    let downloads: DebugSystemDownloads

    init(downloads: DebugSystemDownloads = .shared) {
        self.downloads = downloads
    }

    func supportedLanguages() async -> Set<Language> { Self.languages }

    func status(_ source: Language, _ target: Language) async -> SystemPairStatus {
        guard source != target, Self.languages.contains(source), Self.languages.contains(target) else { return .unsupported }
        return downloads.isInstalled(source, target) ? .installed : .supported
    }

    func translate(_ text: String, _ source: Language, _ target: Language) async throws -> String {
        switch await status(source, target) {
        case .installed: return DebugTranslationTransport.translated(.system, text)
        case .supported: throw SystemLanguagesNotInstalledError(source: source, target: target)
        case .unsupported, .noAnswer: throw SystemTranslationUnavailableError()
        }
    }
}
#endif

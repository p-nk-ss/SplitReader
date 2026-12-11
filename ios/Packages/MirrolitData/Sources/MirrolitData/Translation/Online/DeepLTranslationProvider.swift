import Foundation
import MirrolitCore

/// DeepL v2 (`data/translator/DeepLTranslationProvider.kt`, `api/DeepLApi.kt`). No Hindi.
///
/// Differs from Android: a free-plan key (ending in `:fx`) goes to `api-free.deepl.com`, any other
/// key to `api.deepl.com` ("Differs" 5; Android sends every key to the free host).
public struct DeepLTranslationProvider: TranslationProviderApi {
    public let id: TranslationProvider = .deepl
    private let transport: any HTTPTransport
    private let keys: any TranslatorKeyStore

    public init(transport: any HTTPTransport, keys: any TranslatorKeyStore) {
        self.transport = transport
        self.keys = keys
    }

    public func isConfigured() -> Bool { keys.getKey(.deepl) != nil }

    public func supports(_ source: Language, _ target: Language) -> Bool {
        Self.sourceCode(source) != nil && Self.targetCode(target) != nil
    }

    public func translate(_ text: String, _ source: Language, _ target: Language) async throws -> String {
        guard let key = keys.getKey(.deepl) else { throw OnlineAnswerError("Missing DeepL API key") }
        guard let sourceCode = Self.sourceCode(source) else {
            throw OnlineAnswerError("DeepL does not support source language: \(source.code)")
        }
        guard let targetCode = Self.targetCode(target) else {
            throw OnlineAnswerError("DeepL does not support target language: \(target.code)")
        }
        var request = OnlineRequests.formPost(Self.endpoint(forKey: key), [
            "text": text, "source_lang": sourceCode, "target_lang": targetCode,
        ])
        request.setValue("DeepL-Auth-Key \(key)", forHTTPHeaderField: "Authorization")
        let data = try await transport.send(request)
        let response = try OnlineRequests.decode(Response.self, data, name: "DeepL")
        guard let translated = response.translations?.first?.text else { throw OnlineAnswerError("Empty DeepL response") }
        return translated
    }

    static func endpoint(forKey key: String) -> URL {
        URL(string: key.hasSuffix(":fx") ? "https://api-free.deepl.com/v2/translate" : "https://api.deepl.com/v2/translate")!
    }

    static func sourceCode(_ language: Language) -> String? {
        switch language {
        case .english: "EN"
        case .russian: "RU"
        case .german: "DE"
        case .french: "FR"
        case .spanish: "ES"
        case .italian: "IT"
        case .chinese: "ZH"
        case .japanese: "JA"
        case .portuguese: "PT"
        case .korean: "KO"
        case .turkish: "TR"
        case .arabic: "AR"
        case .ukrainian: "UK"
        case .polish: "PL"
        case .dutch: "NL"
        case .swedish: "SV"
        case .czech: "CS"
        case .hindi: nil   // DeepL has no Hindi: resolve() falls back (UNSUPPORTED_PAIR)
        }
    }

    static func targetCode(_ language: Language) -> String? {
        switch language {
        case .english: "EN-US"
        case .portuguese: "PT-PT"
        default: sourceCode(language)
        }
    }

    private struct Response: Decodable {
        let translations: [Translation]?
        struct Translation: Decodable { let text: String? }
    }
}

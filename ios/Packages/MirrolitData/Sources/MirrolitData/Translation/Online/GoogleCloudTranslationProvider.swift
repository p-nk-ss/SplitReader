import Foundation
import MirrolitCore

/// Google Cloud Translation v2 (`data/translator/GoogleCloudTranslationProvider.kt`,
/// `api/GoogleCloudApi.kt`).
///
/// Differs from Android: the key travels in the `X-goog-api-key` header, never in the URL (Android
/// sends `?key=…`), so no URL anywhere can carry it; the transport's errors carry neither the URL nor
/// a header.
public struct GoogleCloudTranslationProvider: TranslationProviderApi {
    public let id: TranslationProvider = .googleCloud
    private let transport: any HTTPTransport
    private let keys: any TranslatorKeyStore

    public init(transport: any HTTPTransport, keys: any TranslatorKeyStore) {
        self.transport = transport
        self.keys = keys
    }

    public func isConfigured() -> Bool { keys.getKey(.googleCloud) != nil }

    public func translate(_ text: String, _ source: Language, _ target: Language) async throws -> String {
        guard let key = keys.getKey(.googleCloud) else { throw OnlineAnswerError("Missing Google Cloud API key") }
        var request = OnlineRequests.formPost(Self.endpoint, [
            "q": text, "source": Self.code(source), "target": Self.code(target), "format": "text",
        ])
        request.setValue(key, forHTTPHeaderField: "X-goog-api-key")
        let data = try await transport.send(request)
        let response = try OnlineRequests.decode(Response.self, data, name: "Google Cloud")
        guard let translated = response.data?.translations?.first?.translatedText else {
            throw OnlineAnswerError("Empty Google Cloud response")
        }
        return translated
    }

    static let endpoint = URL(string: "https://translation.googleapis.com/language/translate/v2")!

    static func code(_ language: Language) -> String {
        language == .chinese ? "zh-CN" : language.code
    }

    private struct Response: Decodable {
        let data: Payload?
        struct Payload: Decodable { let translations: [Translation]? }
        struct Translation: Decodable { let translatedText: String? }
    }
}

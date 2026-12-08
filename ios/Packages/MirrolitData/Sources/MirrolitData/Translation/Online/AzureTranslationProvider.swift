import Foundation
import MirrolitCore

/// Azure Translator v3 (`data/translator/AzureTranslationProvider.kt`, `api/AzureTranslatorApi.kt`).
/// A global resource authenticates with the key alone; a region-bound one also needs the region
/// header, sent only when the stored region is not blank and not "global" (any case).
public struct AzureTranslationProvider: TranslationProviderApi {
    public let id: TranslationProvider = .azure
    private let transport: any HTTPTransport
    private let keys: any TranslatorKeyStore
    private let endpoints: any TranslatorEndpointStore

    public init(transport: any HTTPTransport, keys: any TranslatorKeyStore, endpoints: any TranslatorEndpointStore) {
        self.transport = transport
        self.keys = keys
        self.endpoints = endpoints
    }

    public func isConfigured() -> Bool { keys.getKey(.azure) != nil }

    public func translate(_ text: String, _ source: Language, _ target: Language) async throws -> String {
        guard let key = keys.getKey(.azure) else { throw OnlineAnswerError("Missing Azure Translator API key") }
        let region = endpoints.getSecondary(.azure)
        let sendsRegion = !region.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && region.caseInsensitiveCompare("global") != .orderedSame
        let query = OnlineRequests.formEncoded(["api-version": "3.0", "from": Self.code(source), "to": Self.code(target)])
        var request = URLRequest(url: URL(string: "https://api.cognitive.microsofttranslator.com/translate?" + query)!)
        request.httpMethod = "POST"
        request.setValue("application/json; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        request.setValue(key, forHTTPHeaderField: "Ocp-Apim-Subscription-Key")
        if sendsRegion { request.setValue(region, forHTTPHeaderField: "Ocp-Apim-Subscription-Region") }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        request.httpBody = try encoder.encode([Item(text: text)])
        let data = try await transport.send(request)
        let response = try OnlineRequests.decode([Answer].self, data, name: "Azure")
        guard let translated = response.first?.translations?.first?.text else { throw OnlineAnswerError("Empty Azure response") }
        return translated
    }

    static func code(_ language: Language) -> String {
        language == .chinese ? "zh-Hans" : language.code
    }

    private struct Item: Encodable {
        let text: String
        enum CodingKeys: String, CodingKey { case text = "Text" }
    }

    private struct Answer: Decodable {
        let translations: [Translation]?
        struct Translation: Decodable { let text: String? }
    }
}

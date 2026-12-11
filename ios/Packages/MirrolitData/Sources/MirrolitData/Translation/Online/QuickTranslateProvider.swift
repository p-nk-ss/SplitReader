import Foundation
import MirrolitCore

/// The free online engine (`data/translator/QuickTranslateProvider.kt`, `api/QuickTranslateApi.kt`):
/// no key, the text goes in the URL. The answer is a nested JSON array; the translated pieces of its
/// first element are joined.
///
/// Differs from Android: an answer that is not that shape is an error, never shown as the
/// translation ("Differs" 6); a URL over `maxURLLength` characters is refused before sending; a
/// redirect (never followed: the transport refuses them all) is the endpoint rate-limiting this
/// address, so it is reported as its 429 (`rateLimited`: the same message and the same backoff).
public struct QuickTranslateProvider: TranslationProviderApi {
    /// The longest URL sent; a longer paragraph is refused before any request.
    static let maxURLLength = 16_000
    static let unexpectedAnswer = OnlineAnswerError("Quick Translate returned an unexpected answer")
    static let tooLong = OnlineAnswerError("Quick Translate can't take a paragraph this long")
    /// What a 3xx answer is reported as: the endpoint's own 429.
    static let rateLimited = TranslationHTTPError(status: 429, reason: "Too Many Requests")

    public let id: TranslationProvider = .quickTranslate
    private let transport: any HTTPTransport

    public init(transport: any HTTPTransport) {
        self.transport = transport
    }

    public func isConfigured() -> Bool { true }

    public func translate(_ text: String, _ source: Language, _ target: Language) async throws -> String {
        let query = OnlineRequests.formEncoded(["client": "gtx", "sl": source.code, "tl": target.code, "dt": "t", "q": text])
        let address = "https://translate.googleapis.com/translate_a/single?" + query
        guard address.utf8.count <= Self.maxURLLength, let url = URL(string: address) else { throw Self.tooLong }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        return try Self.parseTranslation(try await send(request))
    }

    /// The transport's answer; a 3xx is `rateLimited`.
    private func send(_ request: URLRequest) async throws -> Data {
        do {
            return try await transport.send(request)
        } catch let error as TranslationHTTPError where (300...399).contains(error.status) {
            throw Self.rateLimited
        }
    }

    /// Root an array, its first element an array; every entry of that which is a non-empty array
    /// whose first element is a JSON primitive gives a piece.
    static func parseTranslation(_ data: Data) throws -> String {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [Any],
              let sentences = root.first as? [Any] else { throw unexpectedAnswer }
        var builder = ""
        for entry in sentences {
            guard let piece = (entry as? [Any])?.first else { continue }
            if let string = piece as? String {
                builder += string
            } else if let number = piece as? NSNumber {
                // Gson's `asString` of a primitive: a boolean reads "true"/"false".
                builder += CFGetTypeID(number) == CFBooleanGetTypeID() ? (number.boolValue ? "true" : "false") : number.stringValue
            }
        }
        // Android shows the raw JSON for a blank result; here that is an unexpected answer.
        guard !builder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw unexpectedAnswer }
        return builder
    }
}

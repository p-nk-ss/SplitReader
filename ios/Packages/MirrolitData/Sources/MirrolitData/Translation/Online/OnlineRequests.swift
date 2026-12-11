import Foundation

/// An online engine's own failure, worded for the reader ("Empty DeepL response", "Missing Azure
/// Translator API key", …; Android: the `IllegalStateException` / `IllegalArgumentException` message
/// the use case shows). Its text never holds a key, a URL or an answer's body.
public struct OnlineAnswerError: Error, LocalizedError, Equatable, Sendable, CustomStringConvertible {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var errorDescription: String? { message }
    public var description: String { message }
}

/// Request building shared by the online engines.
enum OnlineRequests {
    /// Percent-encodes every byte of the UTF-8 text except ASCII letters, digits and `-._~` (so `+`,
    /// `&` and `=` in a paragraph arrive as themselves, and a space as `%20`).
    static func encode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
    }

    /// `encode(value).utf8.count` without encoding: 1 for an unreserved character, 3 for every other
    /// UTF-8 byte.
    static func encodedLength(_ value: String) -> Int {
        value.unicodeScalars.reduce(0) { $0 + encodedLength($1) }
    }

    static func encodedLength(_ scalar: Unicode.Scalar) -> Int {
        unreserved.contains(scalar) ? 1 : 3 * UTF8.width(scalar)
    }

    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    /// `name=value&…` in the order given, each part encoded (Retrofit's `@Query` list or
    /// `@FormUrlEncoded` fields).
    static func formEncoded(_ fields: KeyValuePairs<String, String>) -> String {
        fields.map { "\(encode($0.key))=\(encode($0.value))" }.joined(separator: "&")
    }

    /// A POST of a form body (`application/x-www-form-urlencoded`).
    static func formPost(_ url: URL, _ fields: KeyValuePairs<String, String>) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(formEncoded(fields).utf8)
        return request
    }

    /// Decodes an answer of the documented shape; any other answer (not JSON, HTML, another shape) is
    /// `"<name> returned an unexpected answer"` — the decoder's own error would describe the body.
    static func decode<T: Decodable>(_ type: T.Type, _ data: Data, name: String) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw OnlineAnswerError("\(name) returned an unexpected answer")
        }
    }
}

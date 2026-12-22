import Foundation
import MirrolitCore

/// The free online engine (`data/translator/QuickTranslateProvider.kt`, `api/QuickTranslateApi.kt`):
/// no key, the text goes in the URL. The answer is a nested JSON array; the translated pieces of its
/// first element are joined.
///
/// Differs from Android: an answer that is not that shape is an error, never shown as the
/// translation ("Differs" 6); a paragraph whose URL would pass `maxURLLength` bytes goes in pieces
/// (`pieces`: whole sentences, one request each, one after another, the answers joined); a
/// redirect (never followed: the transport refuses them all) is the endpoint rate-limiting this
/// address, so it is reported as its 429 (`rateLimited`: the same message and the same backoff).
/// Pieces are sent `piecePause` apart, and a rate-limited piece is repeated alone (`sendPiece`).
public struct QuickTranslateProvider: TranslationProviderApi {
    /// The longest URL sent, in bytes; a longer paragraph goes in pieces.
    static let maxURLLength = 16_000
    static let unexpectedAnswer = OnlineAnswerError("Quick Translate returned an unexpected answer")
    /// A run with no place to cut (no whitespace) too long for one URL.
    static let tooLong = OnlineAnswerError("Quick Translate can't take a paragraph this long")
    /// What a 3xx answer is reported as: the endpoint's own 429.
    static let rateLimited = TranslationHTTPError(status: 429, reason: "Too Many Requests")
    /// The wait before each piece after the first (the user's answer of 2026-12-19): a burst of
    /// requests is what trips the endpoint's rate limit.
    public static let piecePause: Duration = .milliseconds(300)

    public let id: TranslationProvider = .quickTranslate
    private let transport: any HTTPTransport
    /// The only clock (the pause between pieces, a piece's rate-limit backoff), injected so tests
    /// never wait; a cancelled sleep throws, which ends the paragraph at once.
    private let sleep: @Sendable (Duration) async throws -> Void

    public init(
        transport: any HTTPTransport,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.transport = transport
        self.sleep = sleep
    }

    public func isConfigured() -> Bool { true }

    /// A paragraph that fits one URL is one request (a 429 is thrown as it is: the use case repeats
    /// the paragraph). A longer one is translated in `pieces`, one request after another,
    /// `piecePause` apart (cancellation checked before each), the answers joined by
    /// `Sentences.join`. A rate-limited piece is repeated alone (`sendPiece`), the pieces already
    /// translated kept; any piece's final failure fails the whole paragraph (nothing partial is
    /// returned).
    public func translate(_ text: String, _ source: Language, _ target: Language) async throws -> String {
        if let request = Self.request(text, source, target) {
            return try Self.parseTranslation(try await send(request))
        }
        let pieces = try Self.pieces(text, source, target)
        // Only white space, too long for one URL: nothing to translate, the text stays as it is
        // (never a blank request, never "" as a translation).
        if pieces.isEmpty { return text }
        var answers: [String] = []
        for piece in pieces {
            if !answers.isEmpty { try await sleep(Self.piecePause) }
            try Task.checkCancellation()
            guard let request = Self.request(piece, source, target) else { throw Self.tooLong }
            answers.append(try await sendPiece(request))
        }
        return Sentences.join(answers, target)
    }

    /// One piece's translation. A 429 (or a 3xx, read as one) repeats this piece alone after the
    /// use case's own backoff (`TranslateTextUseCase.RATE_LIMIT_BACKOFF`: as many repeats, the same
    /// waits); still limited after that it is `RateLimitRetriesSpentError`, which the use case
    /// reports as the 429 without repeating the paragraph. Any other error is thrown at once.
    private func sendPiece(_ request: URLRequest) async throws -> String {
        let backoff = TranslateTextUseCase.RATE_LIMIT_BACKOFF
        var attempt = 0
        while true {
            do {
                return try Self.parseTranslation(try await send(request))
            } catch let error as TranslationHTTPError where error.status == 429 {
                guard attempt < backoff.count else { throw RateLimitRetriesSpentError(cause: error) }
                try await sleep(backoff[attempt])
                attempt += 1
                try Task.checkCancellation()
            }
        }
    }

    /// The GET for `text`, nil when its URL would pass `maxURLLength` bytes.
    static func request(_ text: String, _ source: Language, _ target: Language) -> URLRequest? {
        let address = address(text, source, target)
        guard address.utf8.count <= maxURLLength, let url = URL(string: address) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        return request
    }

    private static func address(_ text: String, _ source: Language, _ target: Language) -> String {
        let query = OnlineRequests.formEncoded(["client": "gtx", "sl": source.code, "tl": target.code, "dt": "t", "q": text])
        return "https://translate.googleapis.com/translate_a/single?" + query
    }

    /// `text` in pieces whose URLs each fit, in order; concatenated they are `text` (minus the
    /// whitespace-only runs Core's splitter drops). Whole sentences (`Sentences.split`, which also
    /// splits Chinese and Japanese at "。" with no space after it) are packed into a piece while it
    /// fits; a sentence that alone does not fit is cut after the last whitespace — or, for text
    /// written without spaces, after a full-width comma or clause mark ("，、；：") — that keeps the
    /// part under the cap. A run with no such break that does not fit throws `tooLong`. A part of
    /// white space only (a run of spaces longer than a piece) is dropped: no piece is blank.
    static func pieces(_ text: String, _ source: Language, _ target: Language) throws -> [String] {
        let budget = maxURLLength - address("", source, target).utf8.count
        var parts: [(text: String, cost: Int)] = []
        for sentence in Sentences.split(text, source, maxChars: .max) {
            let cost = OnlineRequests.encodedLength(sentence)
            if cost <= budget {
                parts.append((sentence, cost))
            } else {
                parts += try cut(sentence, budget: budget).filter { !isBlank($0.text) }
            }
        }
        var pieces: [String] = []
        var current = "", currentCost = 0
        for part in parts {
            if !current.isEmpty, currentCost + part.cost > budget {
                pieces.append(current)
                current = ""
                currentCost = 0
            }
            current += part.text
            currentCost += part.cost
        }
        if !current.isEmpty { pieces.append(current) }
        return pieces
    }

    private static func isBlank(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy(\.properties.isWhitespace)
    }

    /// Where a sentence too long for one URL may be cut: after whitespace, or after one of the
    /// full-width marks Chinese and Japanese break clauses with.
    private static let fullWidthBreaks: Set<Unicode.Scalar> = ["，", "、", "；", "："]

    /// `sentence` cut into parts of at most `budget` encoded bytes, each ending at a break.
    private static func cut(_ sentence: String, budget: Int) throws -> [(text: String, cost: Int)] {
        let scalars = Array(sentence.unicodeScalars)
        let costs = scalars.map(OnlineRequests.encodedLength)
        var parts: [(text: String, cost: Int)] = []
        var start = 0
        while start < scalars.count {
            var end = start, cost = 0
            var lastBreak: (end: Int, cost: Int)?
            while end < scalars.count, cost + costs[end] <= budget {
                cost += costs[end]
                end += 1
                if scalars[end - 1].properties.isWhitespace || fullWidthBreaks.contains(scalars[end - 1]) {
                    lastBreak = (end, cost)
                }
            }
            if end < scalars.count {
                guard let lastBreak else { throw tooLong }
                (end, cost) = lastBreak
            }
            var part = String.UnicodeScalarView()
            part.append(contentsOf: scalars[start..<end])
            parts.append((String(part), cost))
            start = end
        }
        return parts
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

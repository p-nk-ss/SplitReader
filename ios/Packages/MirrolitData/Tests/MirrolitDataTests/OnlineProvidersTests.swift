import Foundation
import MirrolitCore
import MirrolitCoreTestSupport
import Synchronization
import Testing
@testable import MirrolitData

private func text(_ body: Data?) -> String? { body.map { String(decoding: $0, as: UTF8.self) } }

/// Runs `body` and returns the error it threw (nil when it returned).
private func failure(_ body: () async throws -> Any) async -> (any Error)? {
    do { _ = try await body(); return nil } catch { return error }
}

/// Azure's region as stored, without `TranslatorEndpoints`' "global" default.
private struct FixedRegion: TranslatorEndpointStore {
    let region: String
    func getSecondary(_ p: TranslationProvider) -> String { p == .azure ? region : "" }
    func setSecondary(_ p: TranslationProvider, _ value: String?) {}
}

// MARK: - Quick Translate

/// `QuickTranslateProvider.kt`: a keyless GET with the text in the URL, and a nested array answer.
/// Differs from Android: an answer of another shape is an error, never the "translation".
struct QuickTranslateProviderTests {
    private let answer = #"[[["Привет. ","Hello. ",null,null,10],["Мир","World",null,null,10]],null,"en"]"#

    @Test("en→ru is one GET with client, sl, tl, dt and q in that order, no headers, no body")
    func request() async throws {
        let transport = FakeTransport(json: answer)
        _ = try await QuickTranslateProvider(transport: transport).translate("Hello world", .english, .russian)

        let request = try #require(transport.requests.first)
        #expect(transport.requests.count == 1)
        #expect(request.httpMethod == "GET")
        #expect(request.url?.absoluteString
            == "https://translate.googleapis.com/translate_a/single?client=gtx&sl=en&tl=ru&dt=t&q=Hello%20world")
        #expect((request.allHTTPHeaderFields ?? [:]).isEmpty)
        #expect(request.httpBody == nil)
    }

    @Test("the text is percent-encoded: + & = and non-ASCII arrive as themselves")
    func encoding() async throws {
        let transport = FakeTransport(json: answer)
        _ = try await QuickTranslateProvider(transport: transport).translate("a+b&c=d é", .chinese, .english)

        #expect(transport.requests.first?.url?.absoluteString
            == "https://translate.googleapis.com/translate_a/single?client=gtx&sl=zh&tl=en&dt=t&q=a%2Bb%26c%3Dd%20%C3%A9")
    }

    @Test("the pieces of a multi-piece answer are joined; a short text of several sentences is one request")
    func joined() async throws {
        let transport = FakeTransport(json: answer)
        let result = try await QuickTranslateProvider(transport: transport).translate("Hello. World", .english, .russian)
        #expect(result == "Привет. Мир")
        #expect(transport.requests.count == 1)
    }

    @Test("an answer that is not the documented array is an error, never the raw text",
          arguments: [
              "<html><body>Error 502</body></html>",
              #"{"sentences":[{"trans":"Привет"}]}"#,
              #"[{"trans":"Привет"}]"#,
              #"[[]]"#,
              #"[[["  "]]]"#,
              "",
          ])
    func unexpected(_ body: String) async {
        let error = await failure { try await QuickTranslateProvider(transport: FakeTransport(json: body)).translate("Hi", .english, .russian) }
        #expect(error as? OnlineAnswerError == OnlineAnswerError("Quick Translate returned an unexpected answer"))
    }

    /// The prefix of every en→ru URL, before the encoded text.
    private let prefix = "https://translate.googleapis.com/translate_a/single?client=gtx&sl=en&tl=ru&dt=t&q="

    @Test("a URL of exactly 16,000 characters is sent")
    func longestSent() async throws {
        let transport = FakeTransport(json: answer)
        let paragraph = String(repeating: "a", count: 16_000 - prefix.count)
        _ = try await QuickTranslateProvider(transport: transport).translate(paragraph, .english, .russian)
        #expect(transport.requests.first?.url?.absoluteString.count == 16_000)
    }

    @Test("a run with no whitespace too long for one URL is refused before anything is sent")
    func tooLong() async {
        let transport = FakeTransport(json: answer)
        // One "é" is six characters encoded: the text is short, its URL is not.
        let paragraph = String(repeating: "a", count: 16_000 - prefix.count - 5) + "é"
        let error = await failure { try await QuickTranslateProvider(transport: transport).translate(paragraph, .english, .russian) }
        #expect(error as? OnlineAnswerError == OnlineAnswerError("Quick Translate can't take a paragraph this long"))
        #expect(transport.requests.isEmpty)
    }

    @Test("Quick Translate needs no key")
    func configured() {
        #expect(QuickTranslateProvider(transport: FakeTransport(json: answer)).isConfigured())
    }

    @Test("the encoded length is the encoded text's byte count", arguments: [
        "", "Hello world", "a+b&c=d é", "Это предложение.", "这是句子。", "emoji 👩‍👩‍👧 ok", "-._~ \t\n%",
    ])
    func encodedLength(_ text: String) {
        #expect(OnlineRequests.encodedLength(text) == OnlineRequests.encode(text).utf8.count)
    }
}

// MARK: - Quick Translate in pieces

/// A Quick Translate endpoint that answers each request with `T:` and its own `q` (so the join is
/// visible), records every `q`, and can fail one request or cancel the caller at one.
private final class EchoQuickTransport: HTTPTransport, Sendable {
    private let state = Mutex<[URLRequest]>([])
    /// The requests (1-based) answered with this status instead.
    private let fail: (requests: Set<Int>, status: Int)?
    /// The request (1-based) during which the caller's task is cancelled (its answer still arrives).
    private let cancelAt: Int?

    init(fail: (requests: Set<Int>, status: Int)? = nil, cancelAt: Int? = nil) {
        self.fail = fail
        self.cancelAt = cancelAt
    }

    var requests: [URLRequest] { state.withLock { $0 } }
    var queries: [String] { requests.map(Self.q) }

    static func q(_ request: URLRequest) -> String {
        URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q" }?.value ?? ""
    }

    func send(_ request: URLRequest) async throws -> Data {
        let number = state.withLock { $0.append(request); return $0.count }
        if let fail, fail.requests.contains(number) {
            throw TranslationHTTPError(status: fail.status, reason: URLSessionTransport.reasonPhrase(fail.status))
        }
        if cancelAt == number { withUnsafeCurrentTask { $0?.cancel() } }
        return try JSONSerialization.data(withJSONObject: [[["T:" + Self.q(request), Self.q(request), NSNull(), NSNull(), 10]], NSNull(), "en"])
    }
}

/// A `sleep` that returns at once (or throws when its task is cancelled) and records each duration
/// with the number of requests `transport` had received when it began.
private final class RecordingPause: Sendable {
    private let log = Mutex<[(duration: Duration, afterRequests: Int)]>([])
    private let transport: EchoQuickTransport

    init(_ transport: EchoQuickTransport) { self.transport = transport }

    var entries: [(duration: Duration, afterRequests: Int)] { log.withLock { $0 } }
    var durations: [Duration] { entries.map(\.duration) }

    func sleep(_ duration: Duration) async throws {
        let count = transport.requests.count
        log.withLock { $0.append((duration, count)) }
        try Task.checkCancellation()
    }
}

/// Question 11 (2026-12-11): a paragraph too long for one URL goes in pieces of whole sentences.
@Suite(.timeLimit(.minutes(1)))
struct QuickTranslatePiecesTests {
    private func translate(_ text: String, _ transport: EchoQuickTransport, _ source: Language = .russian,
                           _ target: Language = .english, pause: RecordingPause? = nil) async throws -> String {
        let pause = pause ?? RecordingPause(transport)
        return try await QuickTranslateProvider(transport: transport, sleep: pause.sleep).translate(text, source, target)
    }

    private func urlBytes(_ request: URLRequest) -> Int { request.url!.absoluteString.utf8.count }

    /// 200 Cyrillic sentences: about 9,600 characters, over 50,000 bytes encoded.
    private let russian = (1...200).map { "Это предложение номер \($0) о погоде и о море. " }.joined()
        + "Конец."

    @Test("a long paragraph is sent in pieces of whole sentences, each under the cap, packed, in order")
    func pieces() async throws {
        let transport = EchoQuickTransport()
        let result = try await translate(russian, transport)

        let queries = transport.queries
        #expect(queries.count > 1)
        #expect(transport.requests.allSatisfy { urlBytes($0) <= 16_000 })
        #expect(queries.joined() == russian, "the pieces tile the paragraph: nothing lost, nothing doubled")
        #expect(queries.dropLast().allSatisfy { $0.hasSuffix(". ") }, "every piece ends at a sentence's end")
        // Packed: the next piece's first sentence would not have fitted into the piece before it.
        for (piece, next) in zip(queries, queries.dropFirst()) {
            let firstSentence = String(next[...next.firstIndex(of: ".")!]) + " "
            let request = try #require(QuickTranslateProvider.request(piece, .russian, .english))
            #expect(QuickTranslateProvider.request(piece + firstSentence, .russian, .english) == nil, "\(urlBytes(request))")
        }
        #expect(result == queries.map { "T:" + $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " "))
    }

    @Test("the answers are joined with single spaces: none doubled, none lost")
    func join() async throws {
        let result = try await translate(russian, EchoQuickTransport())
        #expect(!result.contains("  "))
        #expect(!result.hasPrefix(" ") && !result.hasSuffix(" "))
        #expect(result.contains(". T:Это"), "one space between the end of a piece and the next")
    }

    @Test("a text that fits is one request, byte for byte as before")
    func fits() async throws {
        let transport = EchoQuickTransport()
        let text = "Это предложение. И это тоже."
        #expect(try await translate(text, transport) == "T:" + text)
        #expect(transport.requests.map { $0.url!.absoluteString } == [
            "https://translate.googleapis.com/translate_a/single?client=gtx&sl=ru&tl=en&dt=t&q="
                + OnlineRequests.encode(text),
        ])
        #expect(transport.requests.first?.httpMethod == "GET")
        #expect((transport.requests.first?.allHTTPHeaderFields ?? [:]).isEmpty)
    }

    @Test("a failing second piece fails the whole paragraph with its error, and nothing more is sent")
    func failingSecondPiece() async {
        let transport = EchoQuickTransport(fail: (requests: [2], status: 500))
        let error = await failure { try await translate(russian, transport) }
        #expect(error as? TranslationHTTPError == TranslationHTTPError(status: 500, reason: "Internal Server Error"))
        #expect(transport.requests.count == 2)
    }

    @Test("cancelled during a piece: the next piece is not sent")
    func cancellationBetweenPieces() async {
        let transport = EchoQuickTransport(cancelAt: 1)
        let text = russian
        let pause = RecordingPause(transport)
        let task = Task { try await QuickTranslateProvider(transport: transport, sleep: pause.sleep).translate(text, .russian, .english) }
        let error = await failure { try await task.value }
        #expect(error is CancellationError)
        #expect(transport.requests.count == 1)
    }

    // The user's answer of 2026-12-19: pieces 300 ms apart; a rate-limited piece is repeated alone.

    @Test("the pieces are sent 300 ms apart: a pause before each piece after the first, none before the first")
    func pauseBetweenPieces() async throws {
        let transport = EchoQuickTransport()
        let pause = RecordingPause(transport)
        _ = try await translate(russian, transport, pause: pause)
        let count = transport.requests.count
        #expect(count > 2)
        #expect(pause.durations == Array(repeating: .milliseconds(300), count: count - 1))
        #expect(pause.entries.map(\.afterRequests) == Array(1..<count))
    }

    @Test("a rate-limited piece is repeated alone after the 429 backoff; the pieces translated are kept",
          arguments: [429, 302])
    func rateLimitedPieceRepeated(_ status: Int) async throws {
        let clean = EchoQuickTransport()
        let expected = try await translate(russian, clean)
        let pieces = clean.queries

        let transport = EchoQuickTransport(fail: (requests: [2], status: status))
        let pause = RecordingPause(transport)
        let result = try await translate(russian, transport, pause: pause)

        let sentTwiceOnlyTheSecond = transport.queries == [pieces[0], pieces[1]] + pieces.dropFirst()
        #expect(sentTwiceOnlyTheSecond, "only the second piece is sent again")
        let everyPieceKeptOnce = result == expected
        #expect(everyPieceKeptOnce, "the translation is the clean run's: every piece's answer kept once")
        let waits = pause.entries.map { "\($0.duration) after \($0.afterRequests)" }
        #expect(Array(waits.prefix(3)) == ["0.3 seconds after 1", "1.0 seconds after 2", "0.3 seconds after 3"])
        #expect(pause.durations.filter { $0 != .milliseconds(300) } == [TranslateTextUseCase.RATE_LIMIT_BACKOFF[0]])
    }

    @Test("a piece still rate-limited after the backoff fails the paragraph, and nothing more is sent")
    func rateLimitedPieceGivesUp() async {
        let transport = EchoQuickTransport(fail: (requests: [2, 3, 4], status: 429))
        let pause = RecordingPause(transport)
        let error = await failure { try await translate(russian, transport, pause: pause) }
        #expect(error as? RateLimitRetriesSpentError
            == RateLimitRetriesSpentError(cause: TranslationHTTPError(status: 429, reason: "Too Many Requests")))
        #expect(transport.requests.count == 4, "one request for the first piece, three for the second")
        #expect(pause.durations == [.milliseconds(300)] + TranslateTextUseCase.RATE_LIMIT_BACKOFF)
    }

    @Test("a paragraph that fits is sent without a pause and its 429 is thrown as it is (the use case repeats it)")
    func fittingParagraph429() async {
        let transport = EchoQuickTransport(fail: (requests: [1], status: 429))
        let pause = RecordingPause(transport)
        let error = await failure { try await translate("Это предложение.", transport, pause: pause) }
        #expect(error as? TranslationHTTPError == TranslationHTTPError(status: 429, reason: "Too Many Requests"))
        #expect(transport.requests.count == 1)
        #expect(pause.durations.isEmpty)
    }

    @Test("cancelled during the pause between pieces: the work ends at once, the next piece is not sent")
    func cancelledInPiecePause() async {
        let transport = EchoQuickTransport()
        let sleeper = FakeSleeper()
        let text = russian
        let task = Task { try await QuickTranslateProvider(transport: transport, sleep: sleeper.sleep).translate(text, .russian, .english) }
        for await duration in sleeper.sleepsBegun {
            #expect(duration == .milliseconds(300))
            break
        }
        task.cancel()
        let error = await failure { try await task.value }
        #expect(error is CancellationError)
        #expect(transport.requests.count == 1)
    }

    @Test("cancelled during a rate-limited piece's backoff: the work ends at once, the piece is not sent again")
    func cancelledInBackoff() async {
        let transport = EchoQuickTransport(fail: (requests: [2], status: 429))
        let sleeper = FakeSleeper()
        let text = russian
        let task = Task { try await QuickTranslateProvider(transport: transport, sleep: sleeper.sleep).translate(text, .russian, .english) }
        var begun: [Duration] = []
        for await duration in sleeper.sleepsBegun {
            begun.append(duration)
            if begun.count == 1 { sleeper.fireAll() } else { break }
        }
        #expect(begun == [.milliseconds(300), TranslateTextUseCase.RATE_LIMIT_BACKOFF[0]])
        task.cancel()
        let error = await failure { try await task.value }
        #expect(error is CancellationError)
        #expect(transport.requests.count == 2)
    }

    @Test("a single sentence over the cap is cut at whitespace under the cap")
    func longSentence() async throws {
        let transport = EchoQuickTransport()
        let sentence = Array(repeating: "слово", count: 3_000).joined(separator: " ")
        _ = try await translate(sentence, transport)

        let queries = transport.queries
        #expect(queries.count > 1)
        #expect(transport.requests.allSatisfy { urlBytes($0) <= 16_000 })
        #expect(queries.joined() == sentence)
        #expect(queries.dropLast().allSatisfy { $0.hasSuffix(" ") }, "cut after a space, never inside a word")
        // The cut is the last space under the cap: one more word would not have fitted.
        let first = try #require(queries.first)
        #expect(QuickTranslateProvider.request(first + "слово", .russian, .english) == nil)
    }

    @Test("a run with no whitespace that cannot fit, among sentences that could, still fails before sending")
    func unbreakableRun() async {
        let transport = EchoQuickTransport()
        let text = "Это предложение. " + String(repeating: "я", count: 3_000) + ". И ещё одно."
        let error = await failure { try await translate(text, transport) }
        #expect(error as? OnlineAnswerError == OnlineAnswerError("Quick Translate can't take a paragraph this long"))
        #expect(transport.requests.isEmpty)
    }

    @Test("only white space, too long for one URL: the text comes back as it is, nothing is sent")
    func blankOverCap() async throws {
        let transport = EchoQuickTransport()
        let text = String(repeating: " ", count: 6_000)  // %20 each: 18,000 bytes
        #expect(try await translate(text, transport) == text)
        #expect(transport.requests.isEmpty)
    }

    @Test("a run of spaces longer than a piece inside a sentence makes no blank request")
    func longSpaceRun() async throws {
        let transport = EchoQuickTransport()
        // 36,000 bytes of spaces: more than two pieces' worth, so one cut part is only spaces.
        let text = "Слово" + String(repeating: " ", count: 12_000) + "слово."
        let result = try await translate(text, transport)
        #expect(transport.queries.count == 2)
        #expect(transport.queries.allSatisfy { !$0.trimmingCharacters(in: .whitespaces).isEmpty }, "\(transport.queries.map(\.count))")
        #expect(transport.requests.allSatisfy { urlBytes($0) <= 16_000 })
        #expect(result == transport.queries.map { ("T:" + $0).trimmingCharacters(in: .whitespaces) }.joined(separator: " "))
        #expect(result.hasPrefix("T:Слово ") && result.hasSuffix("слово."))
    }

    /// Chinese has no spaces: Core's splitter ends a sentence at "。" with nothing after it.
    @Test("Chinese: pieces end at 。, the answers into English are spaced, into Japanese not")
    func chinese() async throws {
        let text = String(repeating: "这是一个关于天气和大海的很长的句子。", count: 400)
        let english = EchoQuickTransport()
        let result = try await translate(text, english, .chinese, .english)
        #expect(english.queries.count > 1)
        #expect(english.requests.allSatisfy { urlBytes($0) <= 16_000 })
        #expect(english.queries.joined() == text)
        #expect(english.queries.allSatisfy { $0.hasSuffix("。") })
        #expect(result == english.queries.map { "T:" + $0 }.joined(separator: " "))

        let japanese = EchoQuickTransport()
        let joined = try await translate(text, japanese, .chinese, .japanese)
        #expect(joined == japanese.queries.map { "T:" + $0 }.joined())
    }

    @Test("Chinese: a sentence over the cap is cut after a full-width comma; with no break at all it fails")
    func chineseLongSentence() async throws {
        let transport = EchoQuickTransport()
        let sentence = String(repeating: "这是一个分句，", count: 1_000) + "完。"
        _ = try await translate(sentence, transport, .chinese, .english)
        #expect(transport.queries.count > 1)
        #expect(transport.requests.allSatisfy { urlBytes($0) <= 16_000 })
        #expect(transport.queries.joined() == sentence)
        #expect(transport.queries.dropLast().allSatisfy { $0.hasSuffix("，") })

        let unbroken = EchoQuickTransport()
        let error = await failure { try await translate(String(repeating: "中", count: 2_000), unbroken, .chinese, .english) }
        #expect(error as? OnlineAnswerError == OnlineAnswerError("Quick Translate can't take a paragraph this long"))
        #expect(unbroken.requests.isEmpty)
    }
}

// MARK: - Quick Translate in pieces, through the use case

/// A cache that never holds anything.
private struct NoCache: TranslationCache {
    func cached(_ id: String) async -> (original: String, translated: String)? { nil }
    func insert(id: String, original: String, translated: String, target: String) async {}
    func count() -> AsyncStream<Int> { AsyncStream { $0.finish() } }
    func clearAll() async {}
}

private struct NoAbbreviations: AbbreviationSource {
    func forLanguage(_ language: Language) -> Abbreviations { .none }
}

private struct NoParagraphLanguage: LanguageDetector {
    func identify(_ text: String) async -> String? { nil }
    func identifyConfident(_ text: String) async -> String? { nil }
}

/// The real repository and use case over Quick Translate: a rate-limited piece is repeated by the
/// provider only, never the paragraph by the use case on top.
@Suite(.timeLimit(.minutes(1)))
struct QuickTranslatePiecesUseCaseTests {
    private let russian = (1...200).map { "Это предложение номер \($0) о погоде и о море. " }.joined() + "Конец."

    /// Every state of one ru→en segment of `paragraph`, and the use case's own sleeps.
    private func run(_ transport: EchoQuickTransport) async -> (states: [TranslationState], useCaseSleeps: [Duration]) {
        let pause = RecordingPause(transport)
        let useCaseSleeps = Mutex<[Duration]>([])
        let repository = TranslationRepositoryImpl(
            providers: [.quickTranslate: QuickTranslateProvider(transport: transport, sleep: pause.sleep)],
            cache: NoCache(), usage: TranslationUsageTracker(store: InMemoryKeyValueStore()),
            abbreviations: NoAbbreviations())
        let useCase = TranslateTextUseCase(
            repository: repository, paragraphLanguage: ParagraphLanguage(detector: NoParagraphLanguage()),
            sleep: { duration in useCaseSleeps.withLock { $0.append(duration) } })
        var states: [TranslationState] = []
        for await state in useCase(paragraphs: [russian], sourceLanguage: .russian, targetLanguage: .english,
                                   provider: .quickTranslate, detectParagraphs: false) {
            states.append(state)
        }
        return (states, useCaseSleeps.withLock { $0 })
    }

    @Test("a piece still rate-limited fails the paragraph with the 429 text, and the paragraph is not sent again")
    func givesUpOnce() async {
        let transport = EchoQuickTransport(fail: (requests: [2, 3, 4], status: 429))
        let (states, useCaseSleeps) = await run(transport)
        let errors = states.compactMap { state -> String? in
            if case .error(let message, let persistent, _, _) = state { return "\(message) \(persistent)" }
            return nil
        }
        #expect(errors == [
            "Quick Translate (free, online) is temporarily rate-limited — wait a minute or switch to Offline HQ false",
        ])
        #expect(transport.requests.count == 4, "no second round of the whole paragraph")
        #expect(useCaseSleeps.isEmpty, "the use case adds no backoff of its own")
    }

    @Test("a piece rate-limited once: the paragraph is translated with one extra request")
    func recovers() async {
        let clean = EchoQuickTransport()
        _ = await run(clean)
        let transport = EchoQuickTransport(fail: (requests: [2], status: 429))
        let (states, _) = await run(transport)
        #expect(!states.contains { if case .error = $0 { true } else { false } })
        #expect(states.contains { if case .partial(index: 0, _, _) = $0 { true } else { false } })
        #expect(transport.requests.count == clean.requests.count + 1)
    }
}

// MARK: - Google Cloud

struct GoogleCloudTranslationProviderTests {
    private let answer = #"{"data":{"translations":[{"translatedText":"Привет, мир"}]}}"#

    private func provider(_ transport: FakeTransport, key: String? = "g-key") -> GoogleCloudTranslationProvider {
        GoogleCloudTranslationProvider(transport: transport, keys: FakeKeyStore(key.map { [.googleCloud: $0] } ?? [:]))
    }

    @Test("en→ru is a form POST with the key in its header and q, source, target, format in the body")
    func request() async throws {
        let transport = FakeTransport(json: answer)
        let result = try await provider(transport).translate("Hello world", .english, .russian)

        let request = try #require(transport.requests.first)
        #expect(result == "Привет, мир")
        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString == "https://translation.googleapis.com/language/translate/v2")
        #expect(request.allHTTPHeaderFields
            == ["Content-Type": "application/x-www-form-urlencoded", "X-goog-api-key": "g-key"])
        #expect(text(request.httpBody) == "q=Hello%20world&source=en&target=ru&format=text")
    }

    /// Differs from Android (`?key=…`): no URL carries the key, so none can leak it.
    @Test("the key is only in its header: neither the URL nor the body holds it")
    func keyOnlyInHeader() async throws {
        let transport = FakeTransport(json: answer)
        let key = "AIzaSy-SECRET-KEY-42"
        _ = try await provider(transport, key: key).translate("Hello world", .english, .russian)

        let request = try #require(transport.requests.first)
        #expect(request.value(forHTTPHeaderField: "X-goog-api-key") == key)
        #expect(request.url?.absoluteString.contains("SECRET-KEY-42") == false)
        #expect(request.url?.query == nil)
        #expect(text(request.httpBody)?.contains("SECRET-KEY-42") == false)
    }

    @Test("Chinese is zh-CN on either side")
    func chinese() async throws {
        let transport = FakeTransport(json: answer)
        _ = try await provider(transport).translate("你好", .chinese, .english)
        _ = try await provider(transport).translate("Hi", .english, .chinese)
        #expect(transport.requests.map { text($0.httpBody) } == [
            "q=%E4%BD%A0%E5%A5%BD&source=zh-CN&target=en&format=text",
            "q=Hi&source=en&target=zh-CN&format=text",
        ])
    }

    @Test("a missing key is an error and nothing is sent")
    func missingKey() async {
        let transport = FakeTransport(json: answer)
        #expect(!provider(transport, key: nil).isConfigured())
        #expect(provider(transport).isConfigured())
        let error = await failure { try await provider(transport, key: nil).translate("Hi", .english, .russian) }
        #expect(error as? OnlineAnswerError == OnlineAnswerError("Missing Google Cloud API key"))
        #expect(transport.requests.isEmpty)
    }

    @Test("an answer without a translation is the Empty error",
          arguments: [#"{}"#, #"{"data":{}}"#, #"{"data":{"translations":[]}}"#, #"{"data":{"translations":[{}]}}"#])
    func empty(_ body: String) async {
        let error = await failure { try await provider(FakeTransport(json: body)).translate("Hi", .english, .russian) }
        #expect(error as? OnlineAnswerError == OnlineAnswerError("Empty Google Cloud response"))
    }

    @Test("an answer of another shape is an error, never the raw text",
          arguments: ["<html>Service Unavailable</html>", #"[{"translatedText":"x"}]"#, ""])
    func unexpected(_ body: String) async {
        let error = await failure { try await provider(FakeTransport(json: body)).translate("Hi", .english, .russian) }
        #expect(error as? OnlineAnswerError == OnlineAnswerError("Google Cloud returned an unexpected answer"))
    }
}

// MARK: - DeepL

struct DeepLTranslationProviderTests {
    private let answer = #"{"translations":[{"text":"Привет, мир","detected_source_language":"EN"}]}"#

    private func provider(_ transport: FakeTransport, key: String? = "d-key:fx") -> DeepLTranslationProvider {
        DeepLTranslationProvider(transport: transport, keys: FakeKeyStore(key.map { [.deepl: $0] } ?? [:]))
    }

    @Test("en→ru is a form POST with the auth header and text, source_lang, target_lang in the body")
    func request() async throws {
        let transport = FakeTransport(json: answer)
        let result = try await provider(transport).translate("Hello world", .english, .russian)

        let request = try #require(transport.requests.first)
        #expect(result == "Привет, мир")
        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString == "https://api-free.deepl.com/v2/translate")
        #expect(request.allHTTPHeaderFields == [
            "Content-Type": "application/x-www-form-urlencoded",
            "Authorization": "DeepL-Auth-Key d-key:fx",
        ])
        #expect(text(request.httpBody) == "text=Hello%20world&source_lang=EN&target_lang=RU")
    }

    @Test("a free key (:fx) goes to the free host, any other key to api.deepl.com")
    func hostByKey() async throws {
        let transport = FakeTransport(json: answer)
        _ = try await provider(transport, key: "abc:fx").translate("Hi", .english, .russian)
        _ = try await provider(transport, key: "abc").translate("Hi", .english, .russian)
        _ = try await provider(transport, key: "abc:FX-not-free").translate("Hi", .english, .russian)
        #expect(transport.requests.map { $0.url?.absoluteString } == [
            "https://api-free.deepl.com/v2/translate",
            "https://api.deepl.com/v2/translate",
            "https://api.deepl.com/v2/translate",
        ])
    }

    @Test("targets: English is EN-US, Portuguese PT-PT; as sources they stay EN and PT")
    func targetCodes() async throws {
        let transport = FakeTransport(json: answer)
        _ = try await provider(transport).translate("Hi", .russian, .english)
        _ = try await provider(transport).translate("Hi", .english, .portuguese)
        _ = try await provider(transport).translate("Hi", .portuguese, .chinese)
        #expect(transport.requests.map { text($0.httpBody) } == [
            "text=Hi&source_lang=RU&target_lang=EN-US",
            "text=Hi&source_lang=EN&target_lang=PT-PT",
            "text=Hi&source_lang=PT&target_lang=ZH",
        ])
    }

    @Test("Hindi on either side is not supported and is refused before sending")
    func hindi() async {
        let transport = FakeTransport(json: answer)
        let deepL = provider(transport)
        #expect(!deepL.supports(.hindi, .english))
        #expect(!deepL.supports(.english, .hindi))
        #expect(deepL.supports(.english, .russian))
        let source = await failure { try await deepL.translate("Hi", .hindi, .english) }
        let target = await failure { try await deepL.translate("Hi", .english, .hindi) }
        #expect(source as? OnlineAnswerError == OnlineAnswerError("DeepL does not support source language: hi"))
        #expect(target as? OnlineAnswerError == OnlineAnswerError("DeepL does not support target language: hi"))
        #expect(transport.requests.isEmpty)
    }

    @Test("a missing key is an error before the language check, and nothing is sent")
    func missingKey() async {
        let transport = FakeTransport(json: answer)
        #expect(!provider(transport, key: nil).isConfigured())
        #expect(provider(transport).isConfigured())
        let error = await failure { try await provider(transport, key: nil).translate("Hi", .hindi, .english) }
        #expect(error as? OnlineAnswerError == OnlineAnswerError("Missing DeepL API key"))
        #expect(transport.requests.isEmpty)
    }

    @Test("an answer without a translation is the Empty error",
          arguments: [#"{}"#, #"{"translations":[]}"#, #"{"translations":[{"detected_source_language":"EN"}]}"#])
    func empty(_ body: String) async {
        let error = await failure { try await provider(FakeTransport(json: body)).translate("Hi", .english, .russian) }
        #expect(error as? OnlineAnswerError == OnlineAnswerError("Empty DeepL response"))
    }

    @Test("an answer of another shape is an error, never the raw text",
          arguments: ["<html>Bad Gateway</html>", #"[{"text":"x"}]"#, ""])
    func unexpected(_ body: String) async {
        let error = await failure { try await provider(FakeTransport(json: body)).translate("Hi", .english, .russian) }
        #expect(error as? OnlineAnswerError == OnlineAnswerError("DeepL returned an unexpected answer"))
    }
}

// MARK: - Azure

struct AzureTranslationProviderTests {
    private let answer = #"[{"translations":[{"text":"Привет, мир","to":"ru"}]}]"#

    private func provider(_ transport: FakeTransport, key: String? = "a-key", region: String = "global") -> AzureTranslationProvider {
        AzureTranslationProvider(transport: transport, keys: FakeKeyStore(key.map { [.azure: $0] } ?? [:]),
                                 endpoints: FixedRegion(region: region))
    }

    @Test("en→ru is a JSON POST with api-version, from, to in the query and the key header")
    func request() async throws {
        let transport = FakeTransport(json: answer)
        let result = try await provider(transport).translate("Hello \"world\"/", .english, .russian)

        let request = try #require(transport.requests.first)
        #expect(result == "Привет, мир")
        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString == "https://api.cognitive.microsofttranslator.com/translate?api-version=3.0&from=en&to=ru")
        #expect(request.allHTTPHeaderFields == [
            "Content-Type": "application/json; charset=UTF-8",
            "Ocp-Apim-Subscription-Key": "a-key",
        ])
        #expect(text(request.httpBody) == #"[{"Text":"Hello \"world\"/"}]"#)
    }

    @Test("Chinese is zh-Hans on either side")
    func chinese() async throws {
        let transport = FakeTransport(json: answer)
        _ = try await provider(transport).translate("你好", .chinese, .english)
        _ = try await provider(transport).translate("Hi", .english, .chinese)
        #expect(transport.requests.map { $0.url?.query } == ["api-version=3.0&from=zh-Hans&to=en", "api-version=3.0&from=en&to=zh-Hans"])
    }

    @Test("no region header for a blank or global region, in any case", arguments: ["", "  ", "global", "GLOBAL", "Global"])
    func noRegion(_ region: String) async throws {
        let transport = FakeTransport(json: answer)
        _ = try await provider(transport, region: region).translate("Hi", .english, .russian)
        #expect(transport.requests.first?.value(forHTTPHeaderField: "Ocp-Apim-Subscription-Region") == nil)
    }

    @Test("any other region is sent in its header")
    func region() async throws {
        let transport = FakeTransport(json: answer)
        _ = try await provider(transport, region: "westeurope").translate("Hi", .english, .russian)
        #expect(transport.requests.first?.value(forHTTPHeaderField: "Ocp-Apim-Subscription-Region") == "westeurope")
    }

    @Test("the region comes from the endpoint store (TranslatorEndpoints)")
    func storedRegion() async throws {
        let transport = FakeTransport(json: answer)
        let endpoints = TranslatorEndpoints(store: InMemoryKeyValueStore())
        let azure = AzureTranslationProvider(transport: transport, keys: FakeKeyStore([.azure: "a-key"]), endpoints: endpoints)
        _ = try await azure.translate("Hi", .english, .russian)
        endpoints.setSecondary(.azure, " NorthEurope ")
        _ = try await azure.translate("Hi", .english, .russian)
        #expect(transport.requests.map { $0.value(forHTTPHeaderField: "Ocp-Apim-Subscription-Region") } == [nil, "northeurope"])
    }

    @Test("a missing key is an error and nothing is sent; the region is not required")
    func missingKey() async {
        let transport = FakeTransport(json: answer)
        #expect(!provider(transport, key: nil, region: "westeurope").isConfigured())
        #expect(provider(transport).isConfigured())
        let error = await failure { try await provider(transport, key: nil).translate("Hi", .english, .russian) }
        #expect(error as? OnlineAnswerError == OnlineAnswerError("Missing Azure Translator API key"))
        #expect(transport.requests.isEmpty)
    }

    @Test("an answer without a translation is the Empty error",
          arguments: [#"[]"#, #"[{}]"#, #"[{"translations":[]}]"#, #"[{"translations":[{"to":"ru"}]}]"#])
    func empty(_ body: String) async {
        let error = await failure { try await provider(FakeTransport(json: body)).translate("Hi", .english, .russian) }
        #expect(error as? OnlineAnswerError == OnlineAnswerError("Empty Azure response"))
    }

    @Test("an answer of another shape (an object where an array is expected) is an error, never the raw text",
          arguments: [#"{"translations":[{"text":"x"}]}"#, #"{"error":{"code":401000,"message":"denied"}}"#, "<html/>", ""])
    func unexpected(_ body: String) async {
        let error = await failure { try await provider(FakeTransport(json: body)).translate("Hi", .english, .russian) }
        #expect(error as? OnlineAnswerError == OnlineAnswerError("Azure returned an unexpected answer"))
    }
}

// MARK: - Every engine

struct OnlineProvidersErrorTests {
    static let engines: [TranslationProvider] = [.quickTranslate, .googleCloud, .deepl, .azure]

    static func engine(_ id: TranslationProvider, _ transport: FakeTransport) -> any TranslationProviderApi {
        let keys = FakeKeyStore([.googleCloud: "g-key", .deepl: "d-key", .azure: "a-key"])
        switch id {
        case .googleCloud: return GoogleCloudTranslationProvider(transport: transport, keys: keys)
        case .deepl: return DeepLTranslationProvider(transport: transport, keys: keys)
        case .azure: return AzureTranslationProvider(transport: transport, keys: keys, endpoints: FixedRegion(region: "global"))
        default: return QuickTranslateProvider(transport: transport)
        }
    }

    @Test("an HTTP error reaches the caller with its status, sent once (no retry here)",
          arguments: engines, [401, 403, 429, 456, 500])
    func httpStatus(_ id: TranslationProvider, _ status: Int) async {
        let transport = FakeTransport(.status(status))
        let engine = Self.engine(id, transport)
        #expect(engine.id == id)
        let error = await failure { try await engine.translate("Hi", .english, .russian) }
        #expect((error as? TranslationHTTPError)?.status == status)
        #expect(transport.requests.count == 1)
    }

    /// The free endpoint answers a rate-limited address with a redirect (never followed): Quick
    /// Translate reports it exactly as its 429, so the use case shows the rate-limit text and backs off.
    @Test("a 3xx from Quick Translate is its 429, sent once", arguments: [300, 301, 302, 303, 307, 308, 399])
    func quickTranslateRedirect(_ status: Int) async {
        let transport = FakeTransport(.status(status))
        let error = await failure { try await QuickTranslateProvider(transport: transport).translate("Hi", .english, .russian) }
        #expect(error as? TranslationHTTPError == TranslationHTTPError(status: 429, reason: "Too Many Requests"))
        #expect(transport.requests.count == 1)
    }

    @Test("a 3xx from any other engine stays its own HTTP error", arguments: [TranslationProvider.googleCloud, .deepl, .azure], [301, 302, 307])
    func otherRedirect(_ id: TranslationProvider, _ status: Int) async {
        let error = await failure { try await Self.engine(id, FakeTransport(.status(status))).translate("Hi", .english, .russian) }
        #expect((error as? TranslationHTTPError)?.status == status)
    }

    @Test("Quick Translate's other HTTP errors are not rate limits", arguments: [400, 404, 500])
    func quickTranslateOtherStatus(_ status: Int) async {
        let error = await failure { try await QuickTranslateProvider(transport: FakeTransport(.status(status))).translate("Hi", .english, .russian) }
        #expect((error as? TranslationHTTPError)?.status == status)
    }

    @Test("a transport failure reaches the caller as a URLError", arguments: engines)
    func network(_ id: TranslationProvider) async {
        let error = await failure { try await Self.engine(id, FakeTransport(.failure(.notConnectedToInternet))).translate("Hi", .english, .russian) }
        #expect((error as? URLError)?.code == .notConnectedToInternet)
    }
}

// MARK: - URLSessionTransport

/// The transport through `StubURLProtocol` (no network). Serialised: the stub's script table is
/// global state.
@Suite(.serialized, .timeLimit(.minutes(1)))
struct URLSessionTransportTests {
    private func session(timeout: TimeInterval = 30) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        configuration.timeoutIntervalForRequest = timeout
        return URLSession(configuration: configuration)
    }

    private func send(_ url: URL, timeout: TimeInterval = 30) async throws -> Data {
        try await URLSessionTransport(session: session(timeout: timeout)).send(URLRequest(url: url))
    }

    private func ok(_ body: Data, length: Bool = true) -> [StubURLProtocol.Step] {
        [.response(status: 200, headers: length ? ["Content-Length": "\(body.count)"] : [:]), .data(body)]
    }

    @Test("a 2xx answer's body is returned")
    func body() async throws {
        let server = StubServer(ok(Data("[1]".utf8)))
        defer { server.close() }
        #expect(try await send(server.url("/t")) == Data("[1]".utf8))
    }

    @Test("a non-2xx is a TranslationHTTPError with the status and an English reason, never the body")
    func non2xx() async {
        let server = StubServer([.response(status: 403, headers: [:]), .data(Data("secret body".utf8))])
        defer { server.close() }
        let error = await failure { try await send(server.url("/t")) }
        #expect(error as? TranslationHTTPError == TranslationHTTPError(status: 403, reason: "Forbidden"))
    }

    @Test("reason phrases: a fixed English table, empty for an unlisted status")
    func reasons() {
        #expect(URLSessionTransport.reasonPhrase(401) == "Unauthorized")
        #expect(URLSessionTransport.reasonPhrase(429) == "Too Many Requests")
        #expect(URLSessionTransport.reasonPhrase(500) == "Internal Server Error")
        #expect(URLSessionTransport.reasonPhrase(456) == "")
    }

    @Test("a body of exactly 2 MB is read")
    func capExact() async throws {
        let payload = Data(repeating: 0x61, count: URLSessionTransport.maxBodyBytes)
        let server = StubServer(ok(payload, length: false))
        defer { server.close() }
        #expect(try await send(server.url("/t")).count == payload.count)
    }

    @Test("a 3 MB body is refused, announced or not", arguments: [true, false])
    func capRefused(_ announced: Bool) async {
        let server = StubServer(ok(Data(repeating: 0x61, count: 3 * 1024 * 1024), length: announced))
        defer { server.close() }
        let error = await failure { try await send(server.url("/t")) }
        #expect(error as? OnlineAnswerError == URLSessionTransport.bodyTooLarge)
    }

    @Test("one byte over 2 MB, unannounced, is refused")
    func capOneOver() async {
        let server = StubServer(ok(Data(repeating: 0x61, count: URLSessionTransport.maxBodyBytes + 1), length: false))
        defer { server.close() }
        let error = await failure { try await send(server.url("/t")) }
        #expect(error as? OnlineAnswerError == URLSessionTransport.bodyTooLarge)
    }

    @Test("a redirect to another host is not followed: the 3xx is the answer, the other host sees nothing")
    func redirectOtherHost() async {
        let other = StubServer(ok(Data("followed".utf8)))
        defer { other.close() }
        let server = StubServer([.redirect(status: 302, location: other.url("/t")), .response(status: 302, headers: [:])])
        defer { server.close() }
        var request = URLRequest(url: server.url("/t"))
        request.setValue("DeepL-Auth-Key k", forHTTPHeaderField: "Authorization")

        let error = await failure { try await URLSessionTransport(session: session()).send(request) }

        #expect(error as? TranslationHTTPError == TranslationHTTPError(status: 302, reason: "Found"))
        #expect(other.requests.isEmpty)
        #expect(server.requests.count == 1)
    }

    @Test("a redirect to the same host is not followed either")
    func redirectSameHost() async {
        let server = StubServer([.redirect(status: 307, location: URL(string: "https://example.invalid/")!),
                                 .response(status: 307, headers: [:])])
        defer { server.close() }
        let error = await failure { try await send(server.url("/t")) }
        #expect(error as? TranslationHTTPError == TranslationHTTPError(status: 307, reason: "Temporary Redirect"))
        #expect(server.requests.count == 1)
    }

    @Test("a timeout is a URLError, with no userInfo (the session's names the URL)")
    func timeout() async {
        let server = StubServer([.hang])
        defer { server.close() }
        let error = await failure { try await send(server.url("/t?key=SECRET"), timeout: 0.5) }
        let urlError = error as? URLError
        #expect(urlError?.code == .timedOut)
        #expect(urlError?.errorUserInfo.isEmpty == true)
        #expect(urlError?.failingURL == nil)
    }

    @Test("a network failure keeps its code and loses the failing URL")
    func networkFailure() async {
        let server = StubServer([.failNamingURL(.notConnectedToInternet)])
        defer { server.close() }
        let error = await failure { try await send(server.url("/t?key=SECRET")) }
        let urlError = error as? URLError
        #expect(urlError?.code == .notConnectedToInternet)
        #expect(urlError?.errorUserInfo.isEmpty == true)
        #expect(urlError?.failingURL == nil)
    }

    @Test("a cancelled call is a CancellationError")
    func cancelled() async {
        let server = StubServer([.hang])
        defer { server.close() }
        let task = Task { try await send(server.url("/t")) }
        await waitUntil { !server.requests.isEmpty }  // the call is in flight
        task.cancel()
        let error = await failure { try await task.value }
        #expect(error is CancellationError)
    }

    @Test("the production session: ephemeral, no cache, no cookies, a 30 s idle timeout, 120 s for a whole request")
    func production() {
        let configuration = URLSessionTransport.productionSession().configuration
        #expect(configuration.timeoutIntervalForRequest == 30)
        #expect(configuration.timeoutIntervalForResource == 120, "a trickling answer must not hold a paragraph for days")
        #expect(configuration.urlCache == nil)
        #expect(configuration.requestCachePolicy == .reloadIgnoringLocalCacheData)
        #expect(configuration.httpCookieStorage == nil)
        #expect(configuration.httpShouldSetCookies == false)
        #expect(configuration.httpCookieAcceptPolicy == .never)
    }

    /// Review Focus 1: Google's key travels in a request header (before 2026-12-11, in the URL).
    /// Whatever fails, the error the use case shows or logs must carry neither the key nor the URL.
    /// Driven through the real transport (the stub answers for Google's host; nothing reaches the
    /// network).
    @Test("no error from the Google engine holds the key or the URL", arguments: [
        [StubURLProtocol.Step.failNamingURL(.cannotConnectToHost)],
        [.hang],   // the session's own timeout: its error names the URL
        [.response(status: 401, headers: [:]), .data(Data("bad key SECRET-KEY-42".utf8))],
        [.response(status: 200, headers: [:]), .data(Data("<html>SECRET-KEY-42</html>".utf8))],
        [.response(status: 200, headers: [:]), .data(Data("{}".utf8))],
    ])
    func googleKeyNeverInAnError(_ steps: [StubURLProtocol.Step]) async throws {
        let host = "translation.googleapis.com"
        StubURLProtocol.register(host: host, steps: steps)
        defer { StubURLProtocol.unregister(host: host) }
        let google = GoogleCloudTranslationProvider(transport: URLSessionTransport(session: session(timeout: 0.5)),
                                                    keys: FakeKeyStore([.googleCloud: "SECRET-KEY-42"]))

        let error = try #require(await failure { try await google.translate("Hi", .english, .russian) })

        #expect(StubURLProtocol.requests(host: host).first?.value(forHTTPHeaderField: "X-goog-api-key") == "SECRET-KEY-42",
                "the stub saw the request with its key")
        let nsError = error as NSError
        let texts = [String(describing: error), String(reflecting: error), error.localizedDescription,
                     (error as? any LocalizedError)?.errorDescription ?? "", "\(nsError.userInfo)", nsError.debugDescription]
        for text in texts {
            #expect(!text.contains("SECRET-KEY-42"), "\(text)")
            #expect(!text.contains(host), "\(text)")
        }
    }
}

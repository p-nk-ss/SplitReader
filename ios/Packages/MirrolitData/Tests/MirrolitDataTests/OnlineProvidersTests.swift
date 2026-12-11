import Foundation
import MirrolitCore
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

    @Test("the pieces of a multi-piece answer are joined")
    func joined() async throws {
        let result = try await QuickTranslateProvider(transport: FakeTransport(json: answer)).translate("Hello. World", .english, .russian)
        #expect(result == "Привет. Мир")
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

    @Test("a URL over 16,000 characters is refused before anything is sent")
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
        try? await Task.sleep(for: .milliseconds(200))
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

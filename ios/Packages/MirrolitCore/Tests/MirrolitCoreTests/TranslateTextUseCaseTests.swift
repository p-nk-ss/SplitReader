import Foundation
import Testing
@testable import MirrolitCore
import MirrolitCoreTestSupport

private func http(_ status: Int, _ reason: String = "error") -> TranslationHTTPError {
    TranslationHTTPError(status: status, reason: reason)
}

private let packFailure = OfflinePackDownloadError(pair: ModelPair(source: .english, target: .russian)!, bytes: 31_561_787)
private let packFailureText = "Couldn't download the Offline HQ language pack (en→ru, 31 MB). Check your internet and retry."

/// `TranslateTextUseCaseTest.kt`, every case under its Kotlin name with ML Kit read as Offline HQ
/// where the test is about the fallback ("Differs from Android" 2, 4), plus the cases Android does
/// not pin. The injected `sleep` is the clock: no test waits.
@Suite struct TranslateTextUseCaseTests {
    private let clock = RecordingSleep()

    private func useCase(_ repo: any TranslationRepository) -> TranslateTextUseCase {
        TranslateTextUseCase(repository: repo, paragraphLanguage: ParagraphLanguage(detector: NoDetector()), sleep: clock.sleep)
    }

    private func run(
        _ repo: any TranslationRepository, _ paragraphs: [String], _ provider: TranslationProvider,
        _ start: Int = 0, _ end: Int = -1, source: Language = .english, target: Language = .russian
    ) async -> [TranslationState] {
        await collect(useCase(repo)(
            paragraphs: paragraphs, sourceLanguage: source, targetLanguage: target, provider: provider,
            startIndex: start, endIndex: end
        ))
    }

    private func singleError(_ states: [TranslationState]) -> (message: String, persistent: Bool, short: String)? {
        let errors = states.compactMap(\.errorFields)
        #expect(errors.count == 1, "\(states)")
        return errors.first
    }

    @Test("the provider passed in decides whether the offline model is prepared")
    func providerDecidesPrepare() async {
        let repo = ScriptedTranslationRepository(prepareProgress: [0.5])
        let offline = await run(repo, ["a"], .bergamot, 0, 0)
        let online = await run(repo, ["a"], .quickTranslate, 0, 0)
        #expect(offline.contains { $0.isDownloadingModel }, "on-device provider must prepare its model")
        #expect(!online.contains { $0.isDownloadingModel }, "network provider must not prepare a model")
    }

    @Test("a single failing paragraph does not abort the rest of the segment")
    func singleFailure() async {
        let repo = ScriptedTranslationRepository(failOn: ["b"])
        let states = await run(repo, ["a", "b", "c"], .quickTranslate, 0, 2)

        #expect(states.compactMap(\.partial).map { "\($0.index) \($0.text)" } == ["0 t:a", "2 t:c"])
        #expect(states.filter(\.isError).count == 1)
        #expect(states.last?.isError == true, "error must come after the surviving partials")
    }

    @Test("three consecutive failures abort the segment without trying the rest")
    func threeConsecutive() async {
        let repo = ScriptedTranslationRepository(failOn: ["b", "c", "d"])
        let states = await run(repo, ["a", "b", "c", "d", "e"], .quickTranslate, 0, 4)

        #expect(repo.calls == ["a", "b", "c", "d"], "gives up before \"e\"")
        #expect(states.compactMap(\.partial).map(\.index) == [0])
        #expect(states.filter(\.isError).count == 1)
    }

    @Test("interleaved failures never trip the consecutive-failure cutoff")
    func interleaved() async {
        let repo = ScriptedTranslationRepository(failOn: ["b", "d"])
        let states = await run(repo, ["a", "b", "c", "d", "e"], .quickTranslate, 0, 4)

        #expect(repo.calls == ["a", "b", "c", "d", "e"])
        #expect(states.compactMap(\.partial).map(\.index) == [0, 2, 4])
    }

    @Test("failures separated by successes never add up to the cutoff")
    func separatedFailures() async {
        let repo = ScriptedTranslationRepository(failOn: ["b", "d", "f"])
        let states = await run(repo, ["a", "b", "c", "d", "e", "f", "g"], .quickTranslate, 0, 6)

        #expect(repo.calls == ["a", "b", "c", "d", "e", "f", "g"])
        #expect(states.compactMap(\.partial).map(\.index) == [0, 2, 4, 6])
    }

    @Test("the first error of the segment is the one reported")
    func firstErrorReported() async {
        let repo = ScriptedTranslationRepository(failOn: ["b", "d"], error: { $0 == "b" ? http(500, "first") : http(502, "second") })
        let states = await run(repo, ["a", "b", "c", "d"], .quickTranslate, 0, 3)

        #expect(singleError(states)?.message == "Quick Translate (free, online) error (500): first")
    }

    @Test("cancellation propagates instead of being swallowed as a translation failure")
    func cancellationPropagates() async {
        let repo = ScriptedTranslationRepository(failOn: ["b"], error: { _ in CancellationError() })
        let states = await run(repo, ["a", "b", "c"], .quickTranslate, 0, 2)

        #expect(repo.calls == ["a", "b"], "no work after the cancel")
        #expect(states.compactMap(\.partial).map(\.index) == [0])
        #expect(!states.contains { $0.isError })
    }

    @Test("unofficial-provider 429 reads as a temporary rate limit, not an exhausted quota")
    func quick429() async {
        let repo = ScriptedTranslationRepository(failOn: ["a"], error: { _ in http(429, "rate limited") })
        let message = singleError(await run(repo, ["a"], .quickTranslate, 0, 0))?.message

        #expect(message == "Quick Translate (free, online) is temporarily rate-limited — wait a minute or switch to Offline HQ")
    }

    @Test("paid-provider 429 keeps the quota wording")
    func paid429() async {
        let repo = ScriptedTranslationRepository(failOn: ["a"], error: { _ in http(429, "rate limited") })
        let message = singleError(await run(repo, ["a"], .deepl, 0, 0))?.message

        #expect(message == "DeepL quota exceeded — try a different provider")
    }

    @Test("a 429 is retried after a backoff and can still succeed")
    func retry429() async {
        let repo = ScriptedTranslationRepository(transientFailures: ["a": 1], error: { _ in http(429) })
        let states = await run(repo, ["a"], .quickTranslate, 0, 0)

        #expect(repo.calls == ["a", "a"])
        #expect(states.compactMap(\.partial).map { "\($0.index) \($0.text)" } == ["0 t:a"])
        #expect(!states.contains { $0.isError })
        #expect(clock.waits == [.seconds(1)], "retry must wait before re-hitting the endpoint")
    }

    @Test("429 retries are capped before the paragraph counts as failed")
    func retryCap() async {
        let repo = ScriptedTranslationRepository(failOn: ["a"], error: { _ in http(429) })
        let states = await run(repo, ["a"], .quickTranslate, 0, 0)

        #expect(repo.calls == ["a", "a", "a"], "one initial attempt + two backoff retries")
        #expect(clock.waits == TranslateTextUseCase.RATE_LIMIT_BACKOFF)
        #expect(states.filter(\.isError).count == 1)
    }

    /// The user's answer of 2026-12-19: Quick Translate repeats a rate-limited piece itself.
    @Test("a rate limit the engine already retried reads as its 429 and is not retried again")
    func retriesSpent() async {
        let repo = ScriptedTranslationRepository(
            failOn: ["a"], error: { _ in RateLimitRetriesSpentError(cause: http(429, "Too Many Requests")) })
        let e = singleError(await run(repo, ["a"], .quickTranslate, 0, 0))

        #expect(e?.message == "Quick Translate (free, online) is temporarily rate-limited — wait a minute or switch to Offline HQ")
        #expect(e?.persistent == false)
        #expect(repo.calls == ["a"])
        #expect(clock.waits.isEmpty, "no second backoff on top of the engine's")
    }

    @Test("plain network failures are not retried with backoff")
    func networkNotRetried() async {
        let repo = ScriptedTranslationRepository(failOn: ["a"])
        _ = await run(repo, ["a", "b"], .quickTranslate, 0, 1)

        #expect(repo.calls == ["a", "b"])
        #expect(clock.waits.isEmpty, "no backoff for non-429 failures")
    }

    @Test("a clean segment emits every partial and no error")
    func cleanSegment() async {
        let states = await run(ScriptedTranslationRepository(), ["a", "b"], .quickTranslate, 0, 1)

        #expect(states == [.partial(index: 0, text: "t:a", note: nil), .partial(index: 1, text: "t:b", note: nil)])
    }

    @Test("offline providers emit DownloadingModel with forwarded progress before translating")
    func offlineProgress() async {
        let states = await run(ScriptedTranslationRepository(prepareProgress: [0.25, 1]), ["a"], .bergamot)

        #expect(states == [
            .downloadingModel(nil), .downloadingModel(0.25), .downloadingModel(1),
            .partial(index: 0, text: "t:a", note: nil),
        ])
    }

    @Test("online providers never emit DownloadingModel")
    func onlineNoProgress() async {
        let states = await run(ScriptedTranslationRepository(), ["a"], .quickTranslate)

        #expect(!states.contains { $0.isDownloadingModel })
        #expect(states.count == 1)
    }

    @Test("pack download failure is worded with the pair and size")
    func packFailureWording() async {
        let repo = ScriptedTranslationRepository(failOn: ["a"], error: { _ in packFailure })
        let states = await run(repo, ["a"], .bergamot)

        #expect(states.last == .error(message: packFailureText, persistent: false, short: packFailureText))
    }

    @Test("prepare failure emits the error and translates nothing")
    func prepareFailure() async {
        let repo = ScriptedTranslationRepository(prepareError: packFailure)
        let states = await run(repo, ["a", "b"], .bergamot)

        #expect(states.last?.errorFields?.message == packFailureText)
        #expect(!states.contains { $0.partial != nil }, "a pack that never arrived must not translate")
        #expect(repo.calls.isEmpty, "the provider must not be called at all")
    }

    @Test("cancellation during prepare propagates")
    func prepareCancelled() async {
        let repo = ScriptedTranslationRepository(prepareProgress: [0.5], prepareError: CancellationError())
        let states = await run(repo, ["a"], .bergamot)

        #expect(states == [.downloadingModel(nil), .downloadingModel(0.5)], "cancellation must end the stream, not become an error state")
        #expect(repo.calls.isEmpty)
    }

    @Test("a pack download the system cut during prepare ends the request as a cancellation does, with no error state")
    func prepareCutBySystem() async {
        let repo = ScriptedTranslationRepository(prepareProgress: [0.5], prepareError: BackgroundWorkCutError())
        let states = await run(repo, ["a"], .bergamot)

        #expect(states == [.downloadingModel(nil), .downloadingModel(0.5)], "the system's cut became a state: \(states)")
        #expect(repo.calls.isEmpty)
    }

    @Test("engine unavailable says Offline HQ is unavailable without promising ML Kit")
    func engineUnavailable() async {
        let repo = ScriptedTranslationRepository(failOn: ["a"], error: { _ in OfflineEngineUnavailableError(detail: "dlopen") })
        let states = await run(repo, ["a"], .bergamot)

        #expect(states.last == .transientError("Offline HQ isn't available on this device."))
    }

    @Test("a provider without its key emits a persistent error naming the real button")
    func notConfigured() async {
        let repo = ScriptedTranslationRepository(resolution: { p, _ in .notConfigured(p) })
        let states = await run(repo, ["a"], .deepl, 0, 0)

        #expect(repo.calls.isEmpty)
        #expect(repo.prepared.isEmpty)
        #expect(states == [.error(
            message: "DeepL API key isn't set — tap Switch translator to add it",
            persistent: true,
            short: "DeepL API key isn't set"
        )])
    }

    @Test("a 401 from DeepL is a persistent error naming the real button")
    func deepl401() async {
        for status in [401, 403] {
            let repo = ScriptedTranslationRepository(failOn: ["a"], error: { _ in http(status) })
            let e = singleError(await run(repo, ["a"], .deepl, 0, 0))
            #expect(e?.persistent == true)
            #expect(e?.message == "Invalid DeepL API key — tap Switch translator to update it")
            #expect(e?.short == "Invalid DeepL API key")
        }
    }

    /// Question 10 (2026-12-11), iOS only: DeepL's 456 (quota used up) is persistent, like a bad key.
    @Test("a 456 from DeepL is a persistent quota error with its own short text, not retried")
    func deepl456() async {
        let repo = ScriptedTranslationRepository(failOn: ["a"], error: { _ in http(456, "") })
        let e = singleError(await run(repo, ["a"], .deepl, 0, 0))
        #expect(e?.persistent == true)
        #expect(e?.message == "DeepL quota is used up — tap Switch translator to pick another")
        #expect(e?.short == "DeepL quota is used up")
        #expect(repo.calls == ["a"])
        #expect(clock.waits.isEmpty, "no backoff for a used-up quota")
    }

    @Test("a 456 from any other engine stays its transient HTTP error",
          arguments: [TranslationProvider.quickTranslate, .googleCloud, .azure])
    func other456(_ provider: TranslationProvider) async {
        let repo = ScriptedTranslationRepository(failOn: ["a"], error: { _ in http(456, "") })
        let e = singleError(await run(repo, ["a"], provider, 0, 0))
        #expect(e?.persistent == false)
        #expect(e?.message == "\(provider.displayName) error (456): ")
    }

    @Test("a 403 from a keyless provider is transient and names no API key")
    func keyless403() async {
        let repo = ScriptedTranslationRepository(failOn: ["a"], error: { _ in http(403, "Forbidden") })
        let e = singleError(await run(repo, ["a"], .quickTranslate, 0, 0))

        #expect(e?.persistent == false)
        #expect(e?.message == "Quick Translate (free, online) error (403): Forbidden")
    }

    @Test("a network failure is transient and its short text equals the message")
    func networkTransient() async {
        let repo = ScriptedTranslationRepository(failOn: ["a"])
        let e = singleError(await run(repo, ["a"], .quickTranslate, 0, 0))

        #expect(e?.persistent == false)
        #expect(e?.message == "No internet — switch to Offline HQ for offline translation")
        #expect(e?.short == e?.message)
    }

    @Test("a fallback is announced once and the segment is translated by Offline HQ")
    func fallbackAnnounced() async {
        let repo = ScriptedTranslationRepository(resolution: { p, _ in .fallback(requested: p, servedBy: .bergamot, reason: .unsupportedPair) })
        let states = await run(repo, ["a", "b"], .deepl, 0, 1, target: .hindi)

        #expect(states.filter(\.isFallbackNotice) == [.fallbackNotice(requested: .deepl, servedBy: .bergamot, reason: .unsupportedPair)])
        #expect(states.first?.isFallbackNotice == true)
        #expect(repo.served == [.bergamot, .bergamot])
    }

    @Test("an unavailable keyless engine falls back and only Offline HQ is prepared")
    func unavailableFallsBack() async {
        let repo = ScriptedTranslationRepository(resolution: { p, _ in .fallback(requested: p, servedBy: .bergamot, reason: .engineUnavailable) })
        _ = await run(repo, ["a"], .quickTranslate, 0, 0)

        #expect(repo.prepared == [.bergamot], "the broken engine must not be prepared")
        #expect(repo.served == [.bergamot])
    }

    @Test("a network provider falling back to Offline HQ prepares the on-device model")
    func networkFallbackPrepares() async {
        let repo = ScriptedTranslationRepository(resolution: { p, _ in .fallback(requested: p, servedBy: .bergamot, reason: .unsupportedPair) })
        let states = await run(repo, ["a"], .deepl, 0, 0, target: .hindi)

        #expect(states.contains { $0.isDownloadingModel }, "Offline HQ serves, so its pack must be prepared")
    }

    @Test("errors under a fallback name the provider that served")
    func fallbackErrorNamesServer() async {
        let repo = ScriptedTranslationRepository(
            failOn: ["a"], error: { _ in http(500, "server error") },
            resolution: { p, _ in .fallback(requested: p, servedBy: .bergamot, reason: .unsupportedPair) }
        )
        let message = singleError(await run(repo, ["a"], .deepl, 0, 0, target: .hindi))?.message

        #expect(message == "Offline HQ error (500): server error")
    }

    @Test("a prepare failure under a fallback names the provider that served")
    func fallbackPrepareErrorNamesServer() async {
        let repo = ScriptedTranslationRepository(
            prepareError: http(500, "server error"),
            resolution: { p, _ in .fallback(requested: p, servedBy: .bergamot, reason: .unsupportedPair) }
        )
        let message = singleError(await run(repo, ["a"], .deepl, 0, 0, target: .hindi))?.message

        #expect(message == "Offline HQ error (500): server error")
    }

    // ── Not pinned on Android ────────────────────────────────────────────────────────────────────

    @Test("a network failure while Offline HQ serves names its pack, not a switch to Offline HQ")
    func bergamotNetworkFailure() async {
        let repo = ScriptedTranslationRepository(failOn: ["a"])
        let message = singleError(await run(repo, ["a"], .bergamot))?.message

        #expect(message == "Couldn't download the Offline HQ language pack. Check your internet and retry.")
    }

    @Test("the other Offline HQ errors keep Android's wording")
    func packErrorWording() {
        #expect(TranslateTextUseCase.friendlyError(OfflinePackCorruptError(pair: ModelPair(source: .english, target: .german)!), .bergamot)
            == .transientError("The Offline HQ pack was corrupted and could not be re-downloaded."))
        #expect(TranslateTextUseCase.friendlyError(InsufficientStorageError(neededBytes: 63_999_999), .bergamot)
            == .transientError("Not enough storage for the Offline HQ pack (needs 63 MB free)."))
    }

    @Test("a marked transport error reads as no internet; the named errors are matched first")
    func networkMarker() {
        struct Transport: TranslationNetworkFailure {}
        #expect(TranslateTextUseCase.friendlyError(Transport(), .deepl)
            == .transientError("No internet — switch to Offline HQ for offline translation"))
        #expect(TranslateTextUseCase.friendlyError(URLError(.timedOut), .googleCloud)
            == .transientError("No internet — switch to Offline HQ for offline translation"))
        // A pack error is matched by its own row, whoever serves.
        #expect(TranslateTextUseCase.friendlyError(packFailure, .deepl) == .transientError(packFailureText))
    }

    @Test("anything else reads its own message, never localizedDescription")
    func otherErrors() {
        struct Plain: Error {}
        #expect(TranslateTextUseCase.friendlyError(FakeFailure("Empty DeepL response"), .deepl) == .transientError("Empty DeepL response"))
        #expect(TranslateTextUseCase.friendlyError(Plain(), .deepl) == .transientError("Translation failed"))
        #expect(TranslateTextUseCase.friendlyError(NSError(domain: "x", code: 1), .deepl) == .transientError("Translation failed"))
    }

    @Test("the Core translation errors describe themselves")
    func coreErrorDescriptions() {
        let pair = ModelPair(source: .english, target: .russian)!
        #expect(TranslateTextUseCase.message(of: OfflinePackDownloadError(pair: pair, bytes: 5)) == "Offline pack en-ru download failed")
        #expect(TranslateTextUseCase.message(of: OfflinePackCorruptError(pair: pair)) == "Offline pack en-ru is corrupted")
        #expect(TranslateTextUseCase.message(of: InsufficientStorageError(neededBytes: 42)) == "Need 42 bytes free")
        #expect(TranslateTextUseCase.message(of: OfflineEngineUnavailableError(detail: "dlopen")) == "Offline HQ engine unavailable: dlopen")
        #expect(TranslateTextUseCase.message(of: TranslationHTTPError(status: 502, reason: "Bad Gateway")) == "HTTP 502 Bad Gateway")
        #expect(TranslateTextUseCase.message(of: OfflinePackRepairNeededError(pair: pair)) == "Offline pack en-ru needs to be downloaded again")
        #expect(TranslateTextUseCase.message(of: SystemLanguagesNotInstalledError(source: .english, target: .german))
            == "System languages en-de are not downloaded")
        #expect(TranslateTextUseCase.message(of: SystemTranslationUnavailableError()) == "System translation isn't available on this device.")
    }

    // ── System (Apple): its languages are downloaded by iOS, never by a segment ──────────────────

    @Test("System without its languages asks for the download once and neither prepares nor translates")
    func systemNotInstalled() async {
        let repo = ScriptedTranslationRepository(prepareProgress: [0.5], ready: { _ in false })
        let states = await run(repo, ["a", "b"], .system, 0, 1)

        #expect(states == [.needsDownload(source: .english, target: .russian, provider: .system)])
        #expect(repo.prepared.isEmpty)
        #expect(repo.calls.isEmpty)
    }

    @Test("System with its languages translates and prepares nothing")
    func systemInstalled() async {
        let repo = ScriptedTranslationRepository(prepareProgress: [0.5])
        let states = await run(repo, ["a", "b"], .system, 0, 1)

        #expect(states == [.partial(index: 0, text: "t:a", note: nil), .partial(index: 1, text: "t:b", note: nil)])
        #expect(repo.prepared.isEmpty)
        #expect(repo.served == [.system, .system])
    }

    private static let enRu = LanguagePair(.english, .russian)
    private static let tookTooLong = TranslationState.error(
        message: "System translation took too long to answer. Retry, or tap Switch translator.", persistent: false,
        short: "System translation took too long", systemPair: enRu)
    private static let unsupportedPair = TranslationState.error(
        message: "System (Apple) doesn't support EN→RU on this device — tap Switch translator", persistent: true,
        short: "System (Apple) doesn't support EN→RU", systemPair: enRu)
    private static let systemsNo: [(PairReadiness, TranslationState)] = [
        (.missing, .needsDownload(source: .english, target: .russian, provider: .system)),
        (.unsupported, unsupportedPair), (.noAnswer, tookTooLong),
    ]

    @Test("System's three ways not to be ready each say what they are, for the book's pair and a word lookup alike; nothing is translated",
          arguments: systemsNo)
    func systemNotReady(_ answer: PairReadiness, _ said: TranslationState) async {
        let repo = ScriptedTranslationRepository(readiness: { _ in answer })
        #expect(await run(repo, ["a", "b"], .system, 0, 1) == [said])
        #expect(await lookup(repo, .system) == [said])
        #expect(repo.calls.isEmpty && repo.prepared.isEmpty)
    }

    @Test("Offline HQ prepares for every answer but installed, and an online engine asks nothing",
          arguments: [PairReadiness.missing, .unsupported, .noAnswer])
    func otherEnginesKnowNoSilence(_ answer: PairReadiness) async {
        let repo = ScriptedTranslationRepository(prepareProgress: [1], readiness: { _ in answer })
        #expect(await run(repo, ["a"], .bergamot, 0, 0)
            == [.fetchingModel(nil), .fetchingModel(1), .partial(index: 0, text: "t:a", note: nil)])
        #expect(await run(repo, ["a"], .deepl, 0, 0) == [.partial(index: 0, text: "t:a", note: nil)])
    }

    @Test("System's languages found missing by a translate end the segment asking for the download")
    func systemNotInstalledOnTranslate() async {
        let repo = ScriptedTranslationRepository(
            failOn: ["b"], error: { _ in SystemLanguagesNotInstalledError(source: .english, target: .russian) }
        )
        let states = await run(repo, ["a", "b", "c"], .system, 0, 2)

        #expect(states == [
            .partial(index: 0, text: "t:a", note: nil),
            .needsDownload(source: .english, target: .russian, provider: .system),
        ])
        #expect(repo.calls == ["a", "b"], "no paragraph after it is tried")
    }

    @Test("System unavailable reads as its own sentence; a network error never sends it to Offline HQ")
    func systemErrors() {
        struct Transport: TranslationNetworkFailure, LocalizedError {
            var errorDescription: String? { "The connection went away" }
        }
        func shown(_ reason: SystemTranslationUnavailableError.Reason) -> TranslationState {
            TranslateTextUseCase.friendlyError(SystemTranslationUnavailableError(reason), .system)
        }
        #expect(shown(.unavailable) == .error(
            message: "System translation isn't available on this device.", persistent: false,
            short: "System translation isn't available"))
        #expect(shown(.timedOut) == .error(
            message: "System translation took too long to answer. Retry, or tap Switch translator.", persistent: false,
            short: "System translation took too long"))
        #expect(shown(.failed(code: "internalError")) == .error(
            message: "System translation failed (internalError). Retry, or tap Switch translator.", persistent: false,
            short: "System translation failed (internalError)"))
        #expect(shown(.pairUnsupported(.english, .ukrainian)) == .error(
            message: "System (Apple) doesn't support EN→UK on this device — tap Switch translator", persistent: true,
            short: "System (Apple) doesn't support EN→UK", systemPair: LanguagePair(.english, .ukrainian)))
        #expect(TranslateTextUseCase.friendlyError(Transport(), .system) == .transientError("The connection went away"))
    }

    @Test("a System translation that timed out, a pair it lacks, or Apple's \"not installed\" for installed languages ends the segment: the next paragraph would only wait again",
          arguments: [SystemTranslationUnavailableError.Reason.timedOut, .pairUnsupported(.english, .russian), .failed(code: "notInstalled")])
    func systemStopsTheSegment(reason: SystemTranslationUnavailableError.Reason) async {
        let error = SystemTranslationUnavailableError(reason)
        let repo = ScriptedTranslationRepository(failOn: ["b"], error: { _ in error })
        let states = await run(repo, ["a", "b", "c"], .system, 0, 2)

        #expect(states == [.partial(index: 0, text: "t:a", note: nil), TranslateTextUseCase.friendlyError(error, .system)])
        #expect(repo.calls == ["a", "b"])
    }

    @Test("another System failure skips its paragraph, as any engine's does")
    func systemFailureSkipsItsParagraph() async {
        let error = SystemTranslationUnavailableError(.failed(code: "internalError"))
        let repo = ScriptedTranslationRepository(failOn: ["b"], error: { _ in error })
        let states = await run(repo, ["a", "b", "c"], .system, 0, 2)
        #expect(repo.calls == ["a", "b", "c"])
        #expect(states.last == TranslateTextUseCase.friendlyError(error, .system))
    }

    // ── A damaged Offline HQ pack is downloaded again and the paragraph asked once more ──────────

    private let repairNeeded = OfflinePackRepairNeededError(pair: ModelPair(source: .english, target: .russian)!)

    @Test("a damaged pack is downloaded again with its progress shown, and the paragraph translated after it")
    func repair() async {
        let needed = repairNeeded
        let repo = ScriptedTranslationRepository(
            transientFailures: ["a": 1], error: { _ in needed }, prepareProgress: [0.3, 1]
        )
        let states = await run(repo, ["a", "b"], .bergamot, 0, 1)

        #expect(states == [
            .downloadingModel(nil), .downloadingModel(0.3), .downloadingModel(1),
            .fetchingModel(nil), .fetchingModel(0.3), .fetchingModel(1),
            .partial(index: 0, text: "t:a", note: nil),
            .partial(index: 1, text: "t:b", note: nil),
        ])
        #expect(repo.calls == ["a", "a", "b"], "translated once more after the repair, and only that paragraph")
        #expect(repo.prepared == [.bergamot, .bergamot])
    }

    @Test("a pack still damaged after its repair is the corrupt-pack error")
    func repairFailsTwice() async {
        let needed = repairNeeded
        let repo = ScriptedTranslationRepository(transientFailures: ["a": 2], error: { _ in needed }, prepareProgress: [1])
        let states = await run(repo, ["a"], .bergamot)

        #expect(singleError(states)?.message == "The Offline HQ pack was corrupted and could not be re-downloaded.")
        #expect(repo.calls == ["a", "a"])
        #expect(repo.prepared.count == 2, "one repair, not a loop")
    }

    @Test("a repair that did not cure the pack ends the segment: one repair per segment, no download for the next paragraph")
    func oneRepairPerSegment() async {
        let needed = repairNeeded
        let repo = ScriptedTranslationRepository(failOn: ["a", "b", "c"], error: { _ in needed }, prepareProgress: [1])
        let states = await run(repo, ["a", "b", "c"], .bergamot, 0, 2)

        #expect(repo.prepared.count == 2, "the segment's own prepare and one repair")
        #expect(repo.calls == ["a", "a"], "no paragraph after the failed repair is asked")
        #expect(singleError(states)?.message == "The Offline HQ pack was corrupted and could not be re-downloaded.")
        #expect(states.last?.isError == true)

        // Retry: a fresh segment starts a fresh repair.
        _ = await run(repo, ["a", "b", "c"], .bergamot, 0, 2)
        #expect(repo.prepared.count == 4)
    }

    // ── A selection lookup never downloads (`preparesMissingPacks: false`, Plan 2D ruling T6-a) ──

    private func lookup(_ repo: any TranslationRepository, _ provider: TranslationProvider) async -> [TranslationState] {
        await collect(useCase(repo)(
            paragraphs: ["a"], sourceLanguage: .english, targetLanguage: .russian, provider: provider,
            startIndex: 0, endIndex: 0, detectParagraphs: false, preparesMissingPacks: false
        ))
    }

    @Test("a lookup that may not download: a missing pack ends asking for it, nothing prepared or translated")
    func lookupMissingPack() async {
        let repo = ScriptedTranslationRepository(prepareProgress: [0.5], ready: { _ in false })
        let states = await lookup(repo, .bergamot)

        #expect(states == [.needsDownload(source: .english, target: .russian, provider: .bergamot)])
        #expect(repo.prepared.isEmpty, "a download was started")
        #expect(repo.calls.isEmpty)
    }

    @Test("a lookup that may not download asks for the pack of the engine that really answers, after a fallback")
    func lookupMissingPackAfterFallback() async {
        let repo = ScriptedTranslationRepository(
            prepareProgress: [0.5],
            resolution: { p, _ in .fallback(requested: p, servedBy: .bergamot, reason: .unsupportedPair) },
            ready: { _ in false })
        let states = await lookup(repo, .deepl)

        #expect(states == [
            .fallbackNotice(requested: .deepl, servedBy: .bergamot, reason: .unsupportedPair),
            .needsDownload(source: .english, target: .russian, provider: .bergamot),
        ])
        #expect(repo.prepared.isEmpty)
    }

    @Test("a lookup that may not download uses an installed pack without prepare, and an online engine as before")
    func lookupInstalledPack() async {
        let repo = ScriptedTranslationRepository()
        #expect(await lookup(repo, .bergamot) == [.partial(index: 0, text: "t:a", note: nil)])
        #expect(repo.prepared.isEmpty, "prepare, the door to a fetch, was called")
        #expect(await lookup(ScriptedTranslationRepository(ready: { _ in false }), .deepl)
            == [.partial(index: 0, text: "t:a", note: nil)])
    }

    @Test("a lookup that may not download does not repair a damaged pack: it asks for it")
    func lookupDamagedPack() async {
        let needed = repairNeeded
        let repo = ScriptedTranslationRepository(transientFailures: ["a": 1], error: { _ in needed }, prepareProgress: [1])
        let states = await lookup(repo, .bergamot)

        #expect(states == [.needsDownload(source: .english, target: .russian, provider: .bergamot)])
        #expect(repo.prepared.isEmpty, "no prepare, no repair download")
        #expect(repo.calls == ["a"])
    }

    @Test("a damaged pack found again after a cured repair is not repaired twice in one segment")
    func secondDamageInSegment() async {
        let needed = repairNeeded
        let repo = ScriptedTranslationRepository(transientFailures: ["a": 1, "b": 1], error: { _ in needed }, prepareProgress: [1])
        let states = await run(repo, ["a", "b", "c"], .bergamot, 0, 2)

        #expect(repo.prepared.count == 2)
        #expect(repo.calls == ["a", "a", "b"])
        #expect(states.compactMap(\.partial).map(\.index) == [0])
        #expect(singleError(states)?.message == "The Offline HQ pack was corrupted and could not be re-downloaded.")
    }

    @Test("a repair whose download fails ends the segment with that failure, and nothing more is downloaded")
    func repairDownloadFails() async {
        let needed = repairNeeded
        let repo = ScriptedTranslationRepository(
            failOn: ["a", "b"], error: { _ in needed }, prepareProgress: [0.2], prepareErrorOnCall: [2: packFailure]
        )
        let states = await run(repo, ["a", "b", "c"], .bergamot, 0, 2)

        #expect(repo.prepared.count == 2)
        #expect(repo.calls == ["a"], "the paragraph is not asked again without its pack")
        #expect(singleError(states)?.message == packFailureText)
    }

    @Test("a pack not installed when the segment starts is shown as a fetch; an installed one as a check")
    func fetchOrCheck() async {
        let missing = ScriptedTranslationRepository(prepareProgress: [0.4, 1], ready: { _ in false })
        #expect(Array(await run(missing, ["a"], .bergamot, 0, 0).prefix(3))
                == [.fetchingModel(nil), .fetchingModel(0.4), .fetchingModel(1)])

        let installed = ScriptedTranslationRepository(prepareProgress: [1])
        #expect(Array(await run(installed, ["a"], .bergamot, 0, 0).prefix(2))
                == [.downloadingModel(nil), .downloadingModel(1)])
    }

    @Test("no paragraphs: nothing is translated and nothing fails")
    func noParagraphs() async {
        let repo = ScriptedTranslationRepository()
        #expect(await run(repo, [], .quickTranslate).isEmpty)
        #expect(await run(repo, [], .quickTranslate, 0, 0).isEmpty)
        #expect(await run(repo, [], .quickTranslate, 3, 5).isEmpty)
        #expect(repo.calls.isEmpty)
    }

    @Test("one paragraph is translated once, wherever the segment starts")
    func oneParagraph() async {
        let repo = ScriptedTranslationRepository()
        #expect(await run(repo, ["a"], .quickTranslate) == [.partial(index: 0, text: "t:a", note: nil)])
        #expect(await run(repo, ["a"], .quickTranslate, 5) == [.partial(index: 0, text: "t:a", note: nil)])
        #expect(repo.calls == ["a", "a"])
    }

    @Test("a start past the end begins at the last paragraph, then wraps")
    func startPastEnd() async {
        let repo = ScriptedTranslationRepository()
        _ = await run(repo, ["a", "b", "c"], .quickTranslate, 7)
        #expect(repo.calls == ["c", "a", "b"])

        let bounded = ScriptedTranslationRepository()
        _ = await run(bounded, ["a", "b", "c"], .quickTranslate, 7, 9)
        #expect(bounded.calls == ["c"])

        let endBeforeStart = ScriptedTranslationRepository()
        _ = await run(endBeforeStart, ["a", "b", "c"], .quickTranslate, 2, 0)
        #expect(endBeforeStart.calls == ["c"])

        let negative = ScriptedTranslationRepository()
        _ = await run(negative, ["a", "b", "c"], .quickTranslate, -4, 1)
        #expect(negative.calls == ["a", "b"])
    }

    /// A backoff that lasts until its task is cancelled: `sleeping` opens when it starts,
    /// `cancelled` when the cancel reaches it.
    private func endlessBackoff(_ sleeping: Gate, _ cancelled: Gate) -> @Sendable (Duration) async throws -> Void {
        { _ in
            sleeping.open()
            await withTaskCancellationHandler { await cancelled.wait() } onCancel: { cancelled.open() }
            try Task.checkCancellation()
        }
    }

    @Test("cancellation mid-backoff emits nothing more", .timeLimit(.minutes(1)))
    func cancelMidBackoff() async {
        let sleeping = Gate()
        let cancelled = Gate()
        let repo = ScriptedTranslationRepository(failOn: ["a"], error: { _ in http(429) })
        let useCase = TranslateTextUseCase(
            repository: repo, paragraphLanguage: ParagraphLanguage(detector: NoDetector()),
            sleep: endlessBackoff(sleeping, cancelled)
        )
        let log = StateLog()
        let work = Task {
            await useCase.run(
                paragraphs: ["a", "b"], sourceLanguage: .english, targetLanguage: .russian, provider: .quickTranslate,
                startIndex: 0, endIndex: -1, detectParagraphs: true, bookDetectedAs: nil
            ) { log.add($0) }
        }
        await waitUnlessTimedOut(sleeping)
        work.cancel()
        await work.value

        #expect(log.states.isEmpty, "\(log.states)")
        #expect(repo.calls == ["a"], "no retry and no next paragraph after the cancel")
    }

    @Test("ending the iteration cancels the segment's work", .timeLimit(.minutes(1)))
    func consumerCancelStopsWork() async {
        let sleeping = Gate()
        let cancelled = Gate()
        let repo = ScriptedTranslationRepository(failOn: ["b"], error: { _ in http(429) })
        let useCase = TranslateTextUseCase(
            repository: repo, paragraphLanguage: ParagraphLanguage(detector: NoDetector()),
            sleep: endlessBackoff(sleeping, cancelled)
        )
        let stream = useCase(paragraphs: ["a", "b"], sourceLanguage: .english, targetLanguage: .russian, provider: .quickTranslate)
        let consumer = Task { await collect(stream) }
        await waitUnlessTimedOut(sleeping)
        consumer.cancel()
        let states = await consumer.value
        // Passes only when the cancel reached the sleeping work (else the time limit ends it).
        await waitUnlessTimedOut(cancelled)

        #expect(states == [.partial(index: 0, text: "t:a", note: nil)])
        #expect(!Task.isCancelled, "the cancel never reached the work: the time limit ended the test")
        #expect(repo.calls == ["a", "b"])
    }

    /// A cancelled iteration of the prepare stream ends without an error, so the paragraph loop's own
    /// check is what keeps the cancelled segment from translating.
    @Test("a segment cancelled while its pack is prepared translates nothing", .timeLimit(.minutes(1)))
    func cancelDuringPrepare() async {
        let preparing = Gate()
        let repo = ScriptedTranslationRepository(prepareProgress: [0.5], prepareNeverEnds: true)
        let log = StateLog()
        let work = Task {
            await useCase(repo).run(
                paragraphs: ["a", "b"], sourceLanguage: .english, targetLanguage: .russian, provider: .bergamot,
                startIndex: 0, endIndex: -1, detectParagraphs: true, bookDetectedAs: nil
            ) { state in
                log.add(state)
                if state == .downloadingModel(0.5) { preparing.open() }
            }
        }
        await waitUnlessTimedOut(preparing)
        work.cancel()
        await work.value

        #expect(repo.calls.isEmpty, "\(repo.calls)")
        #expect(log.states == [.downloadingModel(nil), .downloadingModel(0.5)])
    }

    @Test("a segment cancelled during its last paragraph reports no error", .timeLimit(.minutes(1)))
    func cancelBeforeFinalError() async {
        let inLast = Gate()
        let release = Gate()
        let repo = ScriptedTranslationRepository(failOn: ["a"], error: { _ in http(500) }, onTranslate: { text in
            guard text == "b" else { return }
            inLast.open()
            await release.wait()   // ignores the cancel: the request finishes anyway
        })
        let log = StateLog()
        let work = Task {
            await useCase(repo).run(
                paragraphs: ["a", "b"], sourceLanguage: .english, targetLanguage: .russian, provider: .quickTranslate,
                startIndex: 0, endIndex: -1, detectParagraphs: true, bookDetectedAs: nil
            ) { log.add($0) }
        }
        await waitUnlessTimedOut(inLast)
        work.cancel()
        release.open()
        await work.value

        #expect(repo.calls == ["a", "b"])
        #expect(!log.states.contains { $0.isError }, "\(log.states)")
    }
}

/// Waits for `gate`; the test's time limit (which cancels the test) ends the wait too.
private func waitUnlessTimedOut(_ gate: Gate) async {
    await withTaskCancellationHandler { await gate.wait() } onCancel: { gate.open() }
}

/// The states a segment emitted through `run`.
final class StateLog: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [TranslationState] = []

    func add(_ state: TranslationState) { lock.withLock { recorded.append(state) } }
    var states: [TranslationState] { lock.withLock { recorded } }
}

/// The real repository under the translate flow: the cases that need both halves.
@Suite struct TranslateThroughRepositoryTests {
    private let deepL = FakeProviderApi(.deepl, prefix: "deepl")
    private let bergamot = FakeProviderApi(.bergamot, prefix: "hq")
    private let cache = FakeTranslationCache()
    private let usage = FakeUsageRecorder()
    private let clock = RecordingSleep()

    private func useCase(_ providers: [TranslationProvider: any TranslationProviderApi]) -> TranslateTextUseCase {
        let repo = TranslationRepositoryImpl(providers: providers, cache: cache, usage: usage, abbreviations: EnglishTitles())
        return TranslateTextUseCase(repository: repo, paragraphLanguage: ParagraphLanguage(detector: NoDetector()), sleep: clock.sleep)
    }

    @Test("an out-of-service Offline HQ reports itself once and translates nothing")
    func bergamotOutOfService() async {
        bergamot.configured = false
        bergamot.prepareError = OfflineEngineUnavailableError(detail: "dlopen")
        let states = await collect(useCase([.bergamot: bergamot])(
            paragraphs: ["a", "b"], sourceLanguage: .english, targetLanguage: .russian, provider: .bergamot
        ))

        #expect(!states.contains { $0.isFallbackNotice })
        #expect(states.filter(\.isError) == [.transientError("Offline HQ isn't available on this device.")])
        #expect(!states.contains { $0.partial != nil })
        #expect(bergamot.calls.isEmpty)
    }

    @Test("a missing Offline HQ reports itself once and translates nothing")
    func bergamotMissing() async {
        let states = await collect(useCase([:])(
            paragraphs: ["a", "b"], sourceLanguage: .english, targetLanguage: .russian, provider: .bergamot
        ))

        // Nothing installed for a missing engine: its prepare reads as a fetch, and fails at once.
        #expect(states == [.fetchingModel(nil), .transientError("Offline HQ isn't available on this device.")])
    }

    @Test("DeepL without Hindi falls back to Offline HQ, announced once, cached under Offline HQ's key")
    func deeplHindiFallback() async {
        deepL.unsupported = [.hindi]
        let states = await collect(useCase([.deepl: deepL, .bergamot: bergamot])(
            paragraphs: ["a", "b"], sourceLanguage: .hindi, targetLanguage: .english, provider: .deepl
        ))

        #expect(states == [
            .fallbackNotice(requested: .deepl, servedBy: .bergamot, reason: .unsupportedPair),
            .downloadingModel(nil), .downloadingModel(0.5),
            .partial(index: 0, text: "hq:a", note: nil), .partial(index: 1, text: "hq:b", note: nil),
        ])
        #expect(deepL.calls.isEmpty)
        #expect(Set(cache.rows.keys) == [
            TranslationCacheKey.compute(.bergamot, "a", .hindi, .english),
            TranslationCacheKey.compute(.bergamot, "b", .hindi, .english),
        ])
    }

    @Test("a 429-retried paragraph is counted once, in UTF-16 units")
    func usageOnceAfterRetry() async {
        deepL.failures = [TranslationHTTPError(status: 429, reason: "Too Many Requests")]
        let states = await collect(useCase([.deepl: deepL])(
            paragraphs: ["a😀"], sourceLanguage: .english, targetLanguage: .russian, provider: .deepl
        ))

        #expect(states == [.partial(index: 0, text: "deepl:a😀", note: nil)])
        #expect(deepL.calls == ["a😀", "a😀"])
        #expect(clock.waits == [.seconds(1)])
        #expect(usage.characters(.deepl) == 3)
    }
}

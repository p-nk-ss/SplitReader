import Foundation

/// An error from the network itself (no connection, a timeout, an unknown host): an online engine's
/// "No internet" row. `URLError` is one; the Data layer marks its own transport errors with it (a
/// Swift type, not an `NSError` subclass: a bridged error loses the conformance).
public protocol TranslationNetworkFailure: Error {}

extension URLError: TranslationNetworkFailure {}

/// `domain/usecase/TranslateTextUseCase.kt`: translates a range of paragraphs through
/// `TranslationRepository`, emitting `TranslationState` updates (model download, per-paragraph
/// partials, a fallback notice, or a friendly error).
///
/// The `provider` argument is the reader's explicit choice, resolved once per segment: a provider
/// missing its API key emits an error and translates nothing; one that can't serve the pair or the
/// device emits a single `fallbackNotice` and the segment is translated by Offline HQ. The engine
/// that serves decides whether its model packs are prepared first (Offline HQ), whether its languages
/// must be downloaded by iOS first (System: `.needsDownload`, nothing translated; a pair it does not
/// translate, or one it gives no answer about, is an error at once), which provider
/// translates, and how errors are worded. A damaged Offline HQ pack is downloaded again (`prepare`,
/// its progress shown) and the paragraph asked once more — at most once per segment: a repair that
/// did not cure the pack ends the segment (Retry starts a fresh one).
///
/// A cancelled segment ends its stream without an `.error`. `sleep` is the only clock (the 429
/// backoff), injected so tests never wait.
public struct TranslateTextUseCase: Sendable {
    public static let MAX_CONSECUTIVE_FAILURES = 3

    /// Waits before re-trying a 429-rejected request; the list's length caps the retries.
    public static let RATE_LIMIT_BACKOFF: [Duration] = [.seconds(1), .seconds(3)]

    private let repository: any TranslationRepository
    private let paragraphLanguage: ParagraphLanguage
    private let sleep: @Sendable (Duration) async throws -> Void

    public init(
        repository: any TranslationRepository,
        paragraphLanguage: ParagraphLanguage,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.repository = repository
        self.paragraphLanguage = paragraphLanguage
        self.sleep = sleep
    }

    /// Downloads what `provider` needs for `language` → `target` (the reader asked to translate a
    /// paragraph in another language). Progress 0…1; empty when nothing needs downloading.
    public func download(_ language: Language, target: Language, provider: TranslationProvider) -> AsyncThrowingStream<Float, any Error> {
        repository.prepare(language, target, provider)
    }

    /// Whether `p` can translate `s` → `t` now, without downloading anything.
    public func readiness(_ s: Language, _ t: Language, _ p: TranslationProvider) async -> PairReadiness {
        await repository.readiness(s, t, p)
    }

    /// Translates the paragraphs in the given index range. When `endIndex < 0` the whole list is
    /// translated, `startIndex` first, then wrapping around.
    ///
    /// `detectParagraphs`: tell each paragraph's own language (`ParagraphLanguage`); off for a
    /// selection in the word popup. `bookDetectedAs`: see `ParagraphLanguage.decide`.
    /// `preparesMissingPacks`: false for a selection lookup, which never calls `prepare` at all (so it
    /// can never fetch). Decided after `resolve()`: when the engine that really answers needs a pack
    /// that is not installed (or turns out damaged), the request ends with
    /// `.needsDownload(source, target, served)` and nothing is translated; an installed pack is used
    /// as it is.
    /// Ending the iteration (or cancelling the task that iterates) cancels the work.
    public func callAsFunction(
        paragraphs: [String],
        sourceLanguage: Language,
        targetLanguage: Language,
        provider: TranslationProvider,
        startIndex: Int = 0,
        endIndex: Int = -1,
        detectParagraphs: Bool = true,
        bookDetectedAs: String? = nil,
        preparesMissingPacks: Bool = true
    ) -> AsyncStream<TranslationState> {
        AsyncStream { continuation in
            let work = Task {
                await run(
                    paragraphs: paragraphs, sourceLanguage: sourceLanguage, targetLanguage: targetLanguage,
                    provider: provider, startIndex: startIndex, endIndex: endIndex,
                    detectParagraphs: detectParagraphs, bookDetectedAs: bookDetectedAs,
                    preparesMissingPacks: preparesMissingPacks
                ) { continuation.yield($0) }
                continuation.finish()
            }
            continuation.onTermination = { _ in work.cancel() }
        }
    }

    /// The segment's work, emitting through `emit`; returns when it is done or cancelled.
    func run(
        paragraphs: [String],
        sourceLanguage: Language,
        targetLanguage: Language,
        provider: TranslationProvider,
        startIndex: Int,
        endIndex: Int,
        detectParagraphs: Bool,
        bookDetectedAs: String?,
        preparesMissingPacks: Bool = true,
        emit: (TranslationState) -> Void
    ) async {
        // Resolved once per segment: the engine that serves every paragraph below.
        let served: TranslationProvider
        switch repository.resolve(provider, sourceLanguage, targetLanguage) {
        case .notConfigured(let p):
            emit(.error(
                message: "\(p.displayName) API key isn't set — tap Switch translator to add it",
                persistent: true,
                short: "\(p.displayName) API key isn't set"
            ))
            return
        case .fallback(let requested, let servedBy, let reason):
            emit(.fallbackNotice(requested: requested, servedBy: servedBy, reason: reason))
            served = servedBy
        case .ready(let p):
            served = p
        }

        // System's languages are downloaded only by iOS's own sheet, at the reader's tap: until they
        // are here nothing is translated and nothing is prepared.
        if served == .system {
            let readiness = await repository.readiness(sourceLanguage, targetLanguage, served)
            if Task.isCancelled { return }
            switch readiness {
            case .installed: break
            case .missing: return emit(.needsDownload(source: sourceLanguage, target: targetLanguage, provider: served))
            case .unsupported:
                return emit(Self.friendlyError(
                    SystemTranslationUnavailableError(.pairUnsupported(sourceLanguage, targetLanguage)), served))
            case .noAnswer: return emit(Self.noAnswer(LanguagePair(sourceLanguage, targetLanguage)))
            }
        }

        // An engine with model packs may have to fetch its pack first; the banner shows that wait,
        // and a failure here is the reader's to see (an unreported pack download looks like a hang).
        if served.usesModelPacks {
            do {
                let fetching = await repository.readiness(sourceLanguage, targetLanguage, served) != .installed
                if !preparesMissingPacks {
                    // A selection lookup: the pack is the reader's to download, never the lookup's;
                    // an installed one is used without `prepare`, which is the only door to a fetch.
                    if fetching {
                        if Task.isCancelled { return }
                        emit(.needsDownload(source: sourceLanguage, target: targetLanguage, provider: served))
                        return
                    }
                } else {
                    try await prepareShowingProgress(sourceLanguage, targetLanguage, served, fetching: fetching, emit)
                }
            } catch {
                if Self.isCancellation(error) { return }
                emit(Self.friendlyError(error, served))
                return
            }
        }

        // One flaky request must not strand the rest of the window untranslated, so failures skip
        // the paragraph and keep going (the planner re-issues unmarked paragraphs later). A run of
        // consecutive failures means the provider is down: give up rather than serially time out.
        var firstError: (any Error)?
        var consecutiveFailures = 0
        var repair = RepairBudget(refused: !preparesMissingPacks)
        for index in Self.order(count: paragraphs.count, startIndex: startIndex, endIndex: endIndex) {
            if Task.isCancelled { return }
            do {
                emit(try await translateParagraph(
                    index, paragraphs[index], sourceLanguage, targetLanguage, served, detectParagraphs, bookDetectedAs,
                    &repair, emit
                ))
                consecutiveFailures = 0
            } catch let e as RepairDidNotCure {
                // The pack is still damaged or missing: asking the next paragraph could only end in
                // another download. The segment stops here; Retry starts a fresh one.
                if Self.isCancellation(e.cause) { return }
                emit(Self.friendlyError(e.cause, served))
                return
            } catch let e as PackDownloadRefused {
                // A damaged pack under a lookup that may not download: the reader's to repair.
                if Task.isCancelled { return }
                emit(.needsDownload(source: e.source, target: e.target, provider: served))
                return
            } catch let e as SystemLanguagesNotInstalledError {
                // The languages went away (or were never checked for this pair): no other paragraph
                // can be translated either.
                if Task.isCancelled { return }
                emit(.needsDownload(source: e.source, target: e.target, provider: served))
                return
            } catch let e as SystemGaveNoAnswer {
                if Task.isCancelled { return }
                emit(Self.noAnswer(e.pair))
                return
            } catch let e as SystemTranslationUnavailableError where Self.endsSegment(e, sourceLanguage) {
                if Task.isCancelled { return }
                emit(Self.friendlyError(e, served))
                return
            } catch {
                if Self.isCancellation(error) { return }
                if firstError == nil { firstError = error }
                consecutiveFailures += 1
                if consecutiveFailures >= Self.MAX_CONSECUTIVE_FAILURES { break }
            }
        }
        // A segment cancelled during its last paragraph reports nothing.
        if Task.isCancelled { return }
        if let firstError { emit(Self.friendlyError(firstError, served)) }
    }

    /// The next paragraph would only wait as long, or be refused, again: the reader is told now. (A pair
    /// of a paragraph in another language says nothing about the book's.)
    private static func endsSegment(_ error: SystemTranslationUnavailableError, _ bookSource: Language) -> Bool {
        switch error.reason {
        case .timedOut: true
        // Apple's "not installed" while the system says the languages are here: the next paragraph fails
        // the same way, each after a status question of its own.
        case .failed(code: "notInstalled"): true
        case let .pairUnsupported(source, _): source == bookSource
        case .unavailable, .failed: false
        }
    }

    /// The indices to translate: `start…end` (clamped) when `endIndex >= 0`, else `start` to the
    /// last, then from the first up to `start`. Empty for no paragraphs (Android would index into
    /// the empty list when `endIndex >= 0`).
    static func order(count: Int, startIndex: Int, endIndex: Int) -> [Int] {
        guard count > 0 else { return [] }
        let start = min(max(startIndex, 0), count - 1)
        if endIndex >= 0 { return Array(start...min(max(endIndex, start), count - 1)) }
        return Array(start..<count) + Array(0..<start)
    }

    /// One paragraph, in whatever language it is in: the book's (translated as usual), another
    /// supported one (translated from it — unless that needs an on-device model that isn't here:
    /// then shown as it is and flagged, never downloaded behind the reader's back), or the target's
    /// or an untranslatable one (shown as it is).
    private func translateParagraph(
        _ index: Int,
        _ paragraph: String,
        _ source: Language,
        _ target: Language,
        _ served: TranslationProvider,
        _ detect: Bool,
        _ bookDetectedAs: String?,
        _ repair: inout RepairBudget,
        _ emit: (TranslationState) -> Void
    ) async throws -> TranslationState {
        let decision: ParagraphLanguage.Decision = detect
            ? await paragraphLanguage.decide(paragraph, book: source, target: target, bookDetectedAs: bookDetectedAs)
            : .book
        switch decision {
        case .book:
            return .partial(index: index, text: try await translateRepairing(paragraph, source, target, served, &repair, emit), note: nil)
        case .keep(let code):
            return .partial(index: index, text: paragraph, note: .original(code))
        case .other(let language):
            if case .ready = repository.resolve(served, language, target) {} else {
                return .partial(index: index, text: paragraph, note: .original(language.code))
            }
            if !served.requiresNetwork {
                switch await repository.readiness(language, target, served) {
                case .installed: break
                case .missing: return .partial(index: index, text: paragraph, note: .needsModel(language, served))
                // Listed, but not a pair this device translates: shown as it is, like an unlisted one.
                case .unsupported: return .partial(index: index, text: paragraph, note: .original(language.code))
                case .noAnswer: throw SystemGaveNoAnswer(pair: LanguagePair(language, target))
                }
            }
            do {
                return .partial(
                    index: index,
                    text: try await translateRepairing(paragraph, language, target, served, &repair, emit),
                    note: .translatedFrom(language)
                )
            } catch let e as SystemTranslationUnavailableError where e.isPersistent {
                // Found only by the translation itself: the same.
                return .partial(index: index, text: paragraph, note: .original(language.code))
            }
        }
    }

    /// Runs `provider`'s `prepare` for `source` → `target`, showing it first without a progress, then
    /// with each progress it reports. The contract with `ReaderTranslationEngine`: `fetching` (the
    /// pack was not installed when asked, or a repair) is emitted as `.fetchingModel`, which the
    /// engine shows for every kind of segment; an installed pack's check is `.downloadingModel`,
    /// which a look-ahead segment keeps silent.
    private func prepareShowingProgress(
        _ source: Language, _ target: Language, _ provider: TranslationProvider, fetching: Bool,
        _ emit: (TranslationState) -> Void
    ) async throws {
        let state: (Float?) -> TranslationState = fetching ? { .fetchingModel($0) } : { .downloadingModel($0) }
        emit(state(nil))
        for try await progress in repository.prepare(source, target, provider) {
            emit(state(progress))
        }
    }

    /// A segment's one repair of a damaged pack; `refused` when the segment may not download.
    struct RepairBudget {
        var used = false
        var refused = false
    }

    /// A damaged pack found under `preparesMissingPacks == false`: the request ends asking for it.
    private struct PackDownloadRefused: Error {
        let source, target: Language
    }

    /// System gave no answer about a paragraph's own language: the segment ends with `noAnswer`.
    private struct SystemGaveNoAnswer: Error {
        let pair: LanguagePair
    }

    /// The system's silence about `pair`: the transient "took too long", with the pair to ask about again.
    private static func noAnswer(_ pair: LanguagePair) -> TranslationState {
        let error = SystemTranslationUnavailableError(.timedOut)
        return .error(message: error.description, persistent: error.isPersistent, short: error.short, systemPair: pair)
    }

    /// The segment's repair did not cure the pack (or it was already used): `cause` is what the
    /// segment ends with — the corrupt-pack error, or the repair download's own failure.
    private struct RepairDidNotCure: Error {
        let cause: any Error
    }

    /// A translate whose pack turned out damaged (`OfflinePackRepairNeededError`) is asked once more
    /// after the pack was downloaded again (`prepare`, the language it was asked in), its progress
    /// shown as a first download's. One repair per segment: a second damaged answer — for this
    /// paragraph or a later one — or a failed repair download throws `RepairDidNotCure`, which ends
    /// the segment without another download.
    private func translateRepairing(
        _ text: String, _ source: Language, _ target: Language, _ provider: TranslationProvider,
        _ repair: inout RepairBudget, _ emit: (TranslationState) -> Void
    ) async throws -> String {
        do {
            return try await translateWithRateLimitRetry(text, source, target, provider)
        } catch let needed as OfflinePackRepairNeededError {
            if repair.refused { throw PackDownloadRefused(source: source, target: target) }
            if repair.used { throw RepairDidNotCure(cause: OfflinePackCorruptError(pair: needed.pair)) }
            repair.used = true
            do {
                try await prepareShowingProgress(source, target, provider, fetching: true, emit)
            } catch {
                throw RepairDidNotCure(cause: error)
            }
            do {
                return try await translateWithRateLimitRetry(text, source, target, provider)
            } catch let again as OfflinePackRepairNeededError {
                throw RepairDidNotCure(cause: OfflinePackCorruptError(pair: again.pair))
            }
        }
    }

    /// A 429 is a *temporary* per-IP rate limit (the unofficial Quick Translate endpoint trips it on
    /// bursts, shared carrier IPs, or VPNs), so the request is retried after a short wait before the
    /// paragraph counts as failed. Other errors are not retried: quota and key problems won't
    /// self-heal, and a dead network is better surfaced fast than serially timed out per retry.
    /// `RateLimitRetriesSpentError` (a long Quick Translate paragraph whose piece was already
    /// retried by the engine with this same backoff) is not retried again.
    private func translateWithRateLimitRetry(
        _ text: String, _ source: Language, _ target: Language, _ provider: TranslationProvider
    ) async throws -> String {
        var attempt = 0
        while true {
            do {
                return try await repository.translate(text, source, target, provider)
            } catch let e as TranslationHTTPError where e.status == 429 && attempt < Self.RATE_LIMIT_BACKOFF.count {
                try await sleep(Self.RATE_LIMIT_BACKOFF[attempt])
                attempt += 1
            }
        }
    }

    /// A `CancellationError`, or any error thrown once the task was cancelled (a cancelled request
    /// fails with its own error type), or a pack download the system cut (`BackgroundWorkCutError`):
    /// the request ends without a state, as a cancelled one does (the reader's engine reads a segment
    /// that stopped short while it was not cancelled as a transient failure, which the banner rule's
    /// background flag hides and retries).
    private static func isCancellation(_ error: any Error) -> Bool {
        error is CancellationError || error is BackgroundWorkCutError || Task.isCancelled
    }

    /// The error state for `error`, naming `provider`, the engine that served. Rows are matched in
    /// Android's order; the Core error types share no supertype, so each is matched by name before
    /// the network row (on Android they are `IOException`s).
    static func friendlyError(_ error: any Error, _ provider: TranslationProvider) -> TranslationState {
        // A rate limit already retried by the engine (Quick Translate's pieces) reads as the 429.
        if let spent = error as? RateLimitRetriesSpentError { return friendlyError(spent.cause, provider) }
        let name = provider.displayName
        // A bad or expired key won't self-heal on retry or on scrolling past it: persistent, and the
        // popup's short text names no button (the popup has none). A keyless provider has no key to
        // blame: its 401/403 falls through to the generic, transient HTTP error.
        if provider.requiresApiKey, let http = error as? TranslationHTTPError, http.status == 401 || http.status == 403 {
            return .error(
                message: "Invalid \(name) API key — tap Switch translator to update it",
                persistent: true,
                short: "Invalid \(name) API key"
            )
        }
        // DeepL's 456: the plan's character quota is used up. Like a bad key it won't come back on a
        // retry (it lasts until the quota resets): persistent, with Switch translator. iOS only
        // (Android shows "DeepL error (456): ").
        if provider == .deepl, let http = error as? TranslationHTTPError, http.status == 456 {
            return .error(
                message: "\(name) quota is used up — tap Switch translator to pick another",
                persistent: true,
                short: "\(name) quota is used up"
            )
        }
        let text: String
        switch error {
        case let e as OfflinePackDownloadError:
            text = "Couldn't download the Offline HQ language pack (\(e.pair.source.code)→\(e.pair.target.code), "
                + "\(e.bytes / 1_000_000) MB). Check your internet and retry."
        case is OfflinePackCorruptError:
            text = "The Offline HQ pack was corrupted and could not be re-downloaded."
        case let e as InsufficientStorageError:
            text = "Not enough storage for the Offline HQ pack (needs \(e.neededBytes / 1_000_000) MB free)."
        case is OfflineEngineUnavailableError:
            text = "Offline HQ isn't available on this device."
        case let e as SystemTranslationUnavailableError:
            var pair: LanguagePair?
            if case let .pairUnsupported(source, target) = e.reason { pair = LanguagePair(source, target) }
            return .error(message: e.description, persistent: e.isPersistent, short: e.short, systemPair: pair)
        case let e as TranslationHTTPError:
            if e.status == 429 {
                // Quick Translate has no quota to exhaust: its 429 is the free endpoint asking for a
                // pause, and "quota exceeded" sends readers hunting for a limit that doesn't exist.
                text = provider == .quickTranslate
                    ? "\(name) is temporarily rate-limited — wait a minute or switch to Offline HQ"
                    : "\(name) quota exceeded — try a different provider"
            } else {
                text = "\(name) error (\(e.status)): \(e.reason)"
            }
        // A thrown `URLError` travels as its bridged `NSError`, which does not carry the marker's
        // conformance: it is matched by type too.
        case is URLError, is any TranslationNetworkFailure:
            // Offline HQ's own downloads fail as `OfflinePackDownloadError`; a bare network error
            // while it serves still names its pack, never "switch to Offline HQ". System is on device
            // too and needs no network of the app's: it reads the error's own message.
            if provider.requiresNetwork {
                text = "No internet — switch to Offline HQ for offline translation"
            } else if provider.usesModelPacks {
                text = "Couldn't download the Offline HQ language pack. Check your internet and retry."
            } else {
                text = message(of: error)
            }
        default:
            text = message(of: error)
        }
        return .transientError(text)
    }

    /// Android's `e.message ?: "Translation failed"`: never `localizedDescription` ("The operation
    /// couldn't be completed…"). The Core error types say it with their `description`; others with
    /// a `LocalizedError.errorDescription` when they have one.
    static func message(of error: any Error) -> String {
        switch error {
        case let e as OfflinePackDownloadError: e.description
        case let e as OfflinePackCorruptError: e.description
        case let e as InsufficientStorageError: e.description
        case let e as OfflineEngineUnavailableError: e.description
        case let e as OfflinePackRepairNeededError: e.description
        case let e as SystemLanguagesNotInstalledError: e.description
        case let e as SystemTranslationUnavailableError: e.description
        case let e as TranslationHTTPError: e.description
        case let e as RateLimitRetriesSpentError: e.description
        default: (error as? any LocalizedError)?.errorDescription ?? "Translation failed"
        }
    }
}

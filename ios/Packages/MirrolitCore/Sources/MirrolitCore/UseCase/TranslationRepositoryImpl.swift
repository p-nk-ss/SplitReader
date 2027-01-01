import Foundation

/// `data/repository/TranslationRepositoryImpl.kt`: translation through the engines, the cache and
/// the usage counters. It never reads preferences and never picks a provider: `translate`,
/// `prepare` and `readiness` use exactly the provider they are given; `resolve` only says who would
/// serve, and the caller announces a replacement.
///
/// Differs from Android: the fallback engine is Offline HQ, and Offline HQ itself always resolves
/// as Ready (its translate call reports why it cannot run); a provider missing from the map is a
/// thrown error, never a trap.
public final class TranslationRepositoryImpl: TranslationRepository {
    /// Suffix of the cache key of a paragraph translated sentence by sentence (`Sentences`).
    // _s2 (Android v32): pieces respect abbreviations and line breaks; _s1 entries are translated anew.
    static let SPLIT_KEY = "_s2"

    /// The engine that serves when the chosen one cannot ("Differs from Android" 2).
    static let FALLBACK: TranslationProvider = .bergamot

    private let providers: [TranslationProvider: any TranslationProviderApi]
    private let cache: any TranslationCache
    private let usage: any TranslationUsageRecorder
    private let abbreviations: any AbbreviationSource

    public init(
        providers: [TranslationProvider: any TranslationProviderApi],
        cache: any TranslationCache,
        usage: any TranslationUsageRecorder,
        abbreviations: any AbbreviationSource
    ) {
        self.providers = providers
        self.cache = cache
        self.usage = usage
        self.abbreviations = abbreviations
    }

    public func resolve(_ p: TranslationProvider, _ s: Language, _ t: Language) -> Resolution {
        // There is no engine behind Offline HQ to fall back to: it serves, and its own error says
        // when it cannot ("Offline HQ isn't available on this device.").
        if p == Self.FALLBACK { return .ready(p) }
        let api = providers[p]
        let configured = api?.isConfigured() == true
        let supports = api?.supports(s, t) == true
        if api != nil && configured && supports { return .ready(p) }
        if p.requiresApiKey && !configured { return .notConfigured(p) }
        if !configured { return .fallback(requested: p, servedBy: Self.FALLBACK, reason: .engineUnavailable) }
        return .fallback(requested: p, servedBy: Self.FALLBACK, reason: .unsupportedPair)
    }

    public func translate(_ text: String, _ s: Language, _ t: Language, _ p: TranslationProvider) async throws -> String {
        let api = try provider(p)
        // Offline HQ takes Chinese/Japanese (and overlong paragraphs) a sentence at a time; System
        // and the online engines handle a paragraph whole. The cache keys the whole paragraph — under
        // its own key when split, so a glued translation cached before splitting is never served.
        let split = p.splitsSentences && Sentences.needsSplitting(text, s)
        let cacheKey = TranslationCacheKey.compute(p, text, s, t) + (split ? Self.SPLIT_KEY : "")
        if let hit = await cache.cached(cacheKey), scalarsEqual(hit.original, text) {
            return hit.translated
        }
        let translated: String
        if split {
            translated = try await Sentences.translateInPieces(text, s, t, abbreviations.forLanguage(s)) {
                try await api.translate($0, s, t)
            }
        } else {
            translated = try await api.translate(text, s, t)
        }
        if p.tracksUsage { usage.record(p, characters: text.utf16Length) }
        await cache.insert(id: cacheKey, original: text, translated: translated, target: t.code)
        return translated
    }

    public func prepare(_ s: Language, _ t: Language, _ p: TranslationProvider) -> AsyncThrowingStream<Float, any Error> {
        do {
            return try provider(p).prepare(s, t)
        } catch {
            return AsyncThrowingStream { $0.finish(throwing: error) }
        }
    }

    public func readiness(_ s: Language, _ t: Language, _ p: TranslationProvider) async -> PairReadiness {
        await providers[p]?.readiness(s, t) ?? .missing
    }

    public func cachedCount() -> AsyncStream<Int> { cache.count() }

    public func clearCache() async { await cache.clearAll() }

    /// The engine for `p`; a missing one is an error the reader sees, not a crash (Android: `error()`).
    private func provider(_ p: TranslationProvider) throws -> any TranslationProviderApi {
        if let api = providers[p] { return api }
        if p == Self.FALLBACK { throw OfflineEngineUnavailableError(detail: "\(p.rawValue) is not available") }
        throw TranslationProviderMissingError(provider: p)
    }
}

/// A provider the composition root did not register (a wiring bug; Android traps on it).
struct TranslationProviderMissingError: Error, LocalizedError, Equatable {
    let provider: TranslationProvider

    var errorDescription: String? { "\(provider.rawValue) is missing" }
}

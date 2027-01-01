import Foundation

/// Translation for the reader and the word popup (`domain/repository/TranslationRepository.kt`).
/// It never reads preferences and never picks a provider: callers pass one. `resolve` is the only
/// place a provider is replaced, and the caller announces the replacement.
public protocol TranslationRepository: Sendable {
    /// Who will translate `s` → `t` for a reader who chose `p`.
    func resolve(_ p: TranslationProvider, _ s: Language, _ t: Language) -> Resolution
    /// Translates with exactly `p` (the provider that serves), through the cache.
    /// Never downloads: an Offline HQ pack that is missing or damaged throws
    /// `OfflinePackRepairNeededError`. `TranslateTextUseCase` is the only caller and must stay so: it
    /// answers that error with `prepare` (its progress shown, in background work) and asks again.
    func translate(_ text: String, _ s: Language, _ t: Language, _ p: TranslationProvider) async throws -> String
    /// Gets `p` ready for the pair (on-device: downloads its models), progress 0…1.
    func prepare(_ s: Language, _ t: Language, _ p: TranslationProvider) -> AsyncThrowingStream<Float, any Error>
    /// Whether `p` can translate the pair now, without downloading anything.
    func readiness(_ s: Language, _ t: Language, _ p: TranslationProvider) async -> PairReadiness
    /// The number of cached translations now, then after every change (an equal count is not
    /// delivered again). Never ends by itself: a failed read is reported and observed again after a
    /// pause; it ends only when the iteration stops.
    func cachedCount() -> AsyncStream<Int>
    func clearCache() async
}

/// The translation cache's rows (`data/local/TranslationDao.kt`), keyed by
/// `TranslationCacheKey.compute` (+ `_s2`). No eviction.
public protocol TranslationCache: Sendable {
    /// The row with this id: the text it was made from and its translation.
    func cached(_ id: String) async -> (original: String, translated: String)?
    /// Stores a row, replacing one with the same id.
    func insert(id: String, original: String, translated: String, target: String) async
    /// The number of rows now, then after every change that alters it. Never ends by itself: a failed
    /// read is reported and observed again after a pause; it ends only when the iteration stops.
    func count() -> AsyncStream<Int>
    func clearAll() async
}

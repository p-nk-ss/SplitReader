import Foundation

/// The translator choice, keys and usage as the settings and the reader see them
/// (`domain/repository/TranslatorSettings.kt` without `noticeShown`). The only writer of the chosen
/// provider. Every command rebuilds `config` and publishes it.
public protocol TranslatorSettings: Sendable {
    /// The last built value.
    var config: TranslatorConfigState { get }
    /// The current value first, then every rebuilt one.
    func configUpdates() -> AsyncStream<TranslatorConfigState>
    func select(_ p: TranslationProvider) async
    /// Stores the key (a nil key keeps the stored one) and the secondary value (Azure's region),
    /// then selects `p`.
    func saveKey(_ p: TranslationProvider, key: String?, secondary: String?) async
    /// Deletes `p`'s key; when `p` is the current provider, the stored choice too.
    func clear(_ p: TranslationProvider) async
    func resetUsage(_ p: TranslationProvider) async
    /// Rebuilds `config` from the stores without writing anything.
    func refresh() async
}

/// The characters each key provider was sent this month (`domain/repository/TranslationUsageStats.kt`).
public protocol TranslationUsageStats: Sendable {
    func usage(_ p: TranslationProvider) -> TranslationUsage
    /// Sets this month's count to 0.
    func reset(_ p: TranslationProvider)
}

/// Counts what a key provider was sent (Android: `TranslationUsageTracker.record`, called by the repository).
public protocol TranslationUsageRecorder: Sendable {
    /// Adds `characters` (UTF-16 units; ignored when ≤ 0) to this month's count.
    func record(_ p: TranslationProvider, characters: Int)
}

/// Per-provider API keys (`domain/repository/TranslatorKeyStore.kt`, without the LibreTranslate cleanup).
public protocol TranslatorKeyStore: Sendable {
    func getKey(_ p: TranslationProvider) -> String?
    /// Stores `value`; nil deletes the key.
    func setKey(_ p: TranslationProvider, _ value: String?)
}

/// Per-provider secondary setting, Azure's region (`domain/repository/TranslatorEndpointStore.kt`,
/// without the LibreTranslate cleanup).
public protocol TranslatorEndpointStore: Sendable {
    /// Azure's region ("global" when none is stored); "" for every other provider.
    func getSecondary(_ p: TranslationProvider) -> String
    /// Stores Azure's region (nil or blank deletes it); nothing for every other provider.
    func setSecondary(_ p: TranslationProvider, _ value: String?)
}

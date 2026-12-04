import Foundation
import MirrolitCore

/// The characters each key provider was sent this month (`TranslationUsageTracker.kt`): one counter
/// per provider and UTC month under `NAME_YYYY-MM` (`DEEPL_2026-12`); old months are kept.
///
/// Differs from Android: `record` is atomic (a lock around read-add-write), so parallel translates
/// lose no count.
public final class TranslationUsageTracker: TranslationUsageStats, TranslationUsageRecorder, @unchecked Sendable {
    private let store: any KeyValueStore
    private let now: @Sendable () -> Date
    private let lock = NSLock()

    public init(store: any KeyValueStore, now: @escaping @Sendable () -> Date = Date.init) {
        self.store = store
        self.now = now
    }

    public func usage(_ p: TranslationProvider) -> TranslationUsage {
        let count = lock.withLock { read(key(p)) }
        return TranslationUsage(charactersThisMonth: count, monthlyLimit: Self.limit(p))
    }

    public func record(_ p: TranslationProvider, characters: Int) {
        guard characters > 0 else { return }
        lock.withLock {
            let key = key(p)
            store.set(read(key) + Int64(characters), forKey: key)
        }
    }

    public func reset(_ p: TranslationProvider) {
        lock.withLock { store.set(Int64(0), forKey: key(p)) }
    }

    /// Google Cloud and DeepL 500 000, Azure 2 000 000, the others none.
    static func limit(_ p: TranslationProvider) -> Int64? {
        switch p {
        case .googleCloud, .deepl: 500_000
        case .azure: 2_000_000
        case .bergamot, .quickTranslate: nil
        }
    }

    private func key(_ p: TranslationProvider) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let parts = calendar.dateComponents([.year, .month], from: now())
        return p.rawValue + "_" + String(format: "%04d-%02d", parts.year!, parts.month!)
    }

    private func read(_ key: String) -> Int64 {
        switch store.object(forKey: key) {
        case let value as Int64: value
        case let value as Int: Int64(value)
        case let value as NSNumber: value.int64Value
        default: 0
        }
    }
}

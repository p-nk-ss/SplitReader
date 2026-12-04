import Foundation
import MirrolitCore

/// Azure's region (`TranslatorEndpoints.kt` without the LibreTranslate cleanup): `azure_region`,
/// "global" when none is stored; every other provider has no secondary value.
public final class TranslatorEndpoints: TranslatorEndpointStore, @unchecked Sendable {
    private static let azureRegionKey = "azure_region"
    private let store: any KeyValueStore

    public init(store: any KeyValueStore) { self.store = store }

    public func getSecondary(_ p: TranslationProvider) -> String {
        guard p == .azure else { return "" }
        return (store.object(forKey: Self.azureRegionKey) as? String) ?? "global"
    }

    /// Trimmed and lower-cased; nil or blank removes the stored region.
    public func setSecondary(_ p: TranslationProvider, _ value: String?) {
        guard p == .azure else { return }
        let region = value?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        store.set(region?.isEmpty == false ? region : nil, forKey: Self.azureRegionKey)
    }
}

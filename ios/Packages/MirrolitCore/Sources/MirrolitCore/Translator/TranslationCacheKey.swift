import CryptoKit
import Foundation

/// The translation cache's row id (`data/repository/TranslationCacheKey.kt`):
/// `<provider name>_<sha256 hex of the text's UTF-8 bytes>_<source code>_<target code>`, e.g.
/// `DEEPL_<64 lower-case hex>_en_ru`. Only the text is hashed. The repository appends `_s2` for a
/// paragraph translated sentence by sentence.
public enum TranslationCacheKey {
    public static func compute(
        _ provider: TranslationProvider, _ text: String, _ source: Language, _ target: Language
    ) -> String {
        let hex = SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
        return "\(provider.rawValue)_\(hex)_\(source.code)_\(target.code)"
    }
}

import Foundation

/// `domain/model/Language.kt`: the languages the app translates between. The case order is the
/// picker grid's (3 columns, Android's enum order); the raw value is the ISO 639-1 code the engines
/// need and the one persisted (cache keys, preferences) — never change it. Names are endonyms.
public enum Language: String, CaseIterable, Sendable {
    case english = "en"
    case ukrainian = "uk"
    case german = "de"
    case french = "fr"
    case spanish = "es"
    case italian = "it"
    case portuguese = "pt"
    case dutch = "nl"
    case polish = "pl"
    case chinese = "zh"
    case japanese = "ja"
    case korean = "ko"
    case arabic = "ar"
    case hindi = "hi"
    case turkish = "tr"
    case swedish = "sv"
    case czech = "cs"
    case russian = "ru"

    public var code: String { rawValue }

    public var displayName: String {
        switch self {
        case .english: "English"
        case .ukrainian: "Українська"
        case .german: "Deutsch"
        case .french: "Français"
        case .spanish: "Español"
        case .italian: "Italiano"
        case .portuguese: "Português"
        case .dutch: "Nederlands"
        case .polish: "Polski"
        case .chinese: "中文"
        case .japanese: "日本語"
        case .korean: "한국어"
        case .arabic: "العربية"
        case .hindi: "हिन्दी"
        case .turkish: "Türkçe"
        case .swedish: "Svenska"
        case .czech: "Čeština"
        case .russian: "Русский"
        }
    }

    /// The language's English name, fixed (not the device's locale data): the no-voice notice's
    /// "No German voice on this device …".
    public var englishName: String {
        switch self {
        case .english: "English"
        case .ukrainian: "Ukrainian"
        case .german: "German"
        case .french: "French"
        case .spanish: "Spanish"
        case .italian: "Italian"
        case .portuguese: "Portuguese"
        case .dutch: "Dutch"
        case .polish: "Polish"
        case .chinese: "Chinese"
        case .japanese: "Japanese"
        case .korean: "Korean"
        case .arabic: "Arabic"
        case .hindi: "Hindi"
        case .turkish: "Turkish"
        case .swedish: "Swedish"
        case .czech: "Czech"
        case .russian: "Russian"
        }
    }

    /// The short label shown in the UI: the uppercased code, except Ukrainian's "UA" ("UK" reads as
    /// the United Kingdom).
    public var badge: String {
        self == .ukrainian ? "UA" : code.uppercased()
    }

    /// The language with exactly this code; English for any other.
    public static func fromCode(_ code: String) -> Language {
        fromCodeOrNull(code) ?? .english
    }

    /// The language with exactly this code, or nil when the app does not support it.
    public static func fromCodeOrNull(_ code: String) -> Language? {
        Language(rawValue: code)
    }
}

import Foundation

/// Android `languageName` (`presentation/reader/ReaderChrome.kt`): how the reader names a language
/// in its notes, banners and the word bubble. One helper for all of them, so a paragraph's note and
/// the bubble never name the same language differently.
public enum LanguageName {
    /// A language tag's English name ("fi" → "Finnish", "hi-latn" → "Hindi (Latin)"), capitalised,
    /// or the tag uppercased when it is not known.
    public static func english(_ code: String) -> String {
        guard let name = Locale(identifier: "en").localizedString(forIdentifier: code), !name.isEmpty,
              name.lowercased() != code.lowercased() else { return code.uppercased() }
        return name.prefix(1).uppercased() + name.dropFirst()
    }
}

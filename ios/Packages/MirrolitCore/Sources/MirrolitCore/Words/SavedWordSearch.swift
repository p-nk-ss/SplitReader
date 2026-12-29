import Foundation

/// The rule of the Words search, in one place: `SavedWordRepository`'s adapters both ask it.
///
/// A word is found when it or its translation starts with the query, case ignored in every script
/// (no locale), every character plain. An empty query finds every word. The start is compared twice:
/// - scalar by scalar (`.literal`), as the letters are typed and as Android's `LIKE` does: a base
///   letter finds the word where it carries combining signs (Hindi vowel signs, Arabic vowel marks,
///   a decomposed accent);
/// - by whole characters: a composed and a decomposed form of one letter find each other.
///
/// So accents count, except that "e" finds a decomposed "é" (accepted: the old `LIKE` did too).
public enum SavedWordSearch {
    public static func matches(_ word: SavedWord, _ query: String) -> Bool {
        query.isEmpty || starts(word.word, with: query) || starts(word.translation, with: query)
    }

    private static func starts(_ text: String, with query: String) -> Bool {
        text.range(of: query, options: [.caseInsensitive, .anchored, .literal]) != nil
            || text.range(of: query, options: [.caseInsensitive, .anchored]) != nil
    }
}

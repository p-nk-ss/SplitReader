import Foundation

/// The word a Save stores (SaveWordUseCase.kt:11-12): Kotlin `trim()`, then the non-letter-or-digit
/// UTF-16 units stripped at both ends (Kotlin's per-`Char` `isLetterOrDigit`; a surrogate half
/// never is one, so an emoji or a CJK Extension B character at an edge goes), then Kotlin
/// `lowercase()`. "" when no letter or digit is left.
///
/// Differs from Kotlin in one way (Phase 4B "Differs from Android" 3): the two ends are widened back
/// to whole characters within the trimmed text, as `SelectionText.word` does, so a trailing
/// combining mark ("café" written with U+0301, Hindi "नमस्ते") stays with its letter — the word saved
/// is the word the bubble shows. Kotlin's trim drops that mark.
public func normalizeWord(_ raw: String) -> String {
    let trimmed = raw.kotlinTrim()
    let units = Array(trimmed.utf16)
    let isLetterOrDigit = { (unit: UTF16.CodeUnit) in utf16UnitIsLetter(unit) || utf16UnitIsDigit(unit) }
    guard let first = units.firstIndex(where: isLetterOrDigit),
          let last = units.lastIndex(where: isLetterOrDigit) else { return "" }
    let ns = trimmed as NSString
    let start = ns.rangeOfComposedCharacterSequence(at: first).location
    let end = NSMaxRange(ns.rangeOfComposedCharacterSequence(at: last))
    return ns.substring(with: NSRange(location: start, length: end - start)).kotlinLowercased()
}

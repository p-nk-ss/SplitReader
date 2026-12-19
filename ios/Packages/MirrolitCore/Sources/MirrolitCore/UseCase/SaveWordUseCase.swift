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

/// What a Save did (SaveWordUseCase.kt's `SaveWordResult`).
public enum SaveWordResult: Equatable, Sendable { case saved, duplicate, empty }

/// Saves a word (SaveWordUseCase.kt): normalises it (`normalizeWord`); an empty result is `.empty`
/// and writes nothing; otherwise one `insertIfAbsent` — one row per (word, source language) — gives
/// `.saved` or `.duplicate`. It stores the translation the bubble already shows: it never translates.
public struct SaveWordUseCase: Sendable {
    private let repository: any SavedWordRepository
    private let now: @Sendable () -> Int64

    public init(
        repository: any SavedWordRepository,
        now: @escaping @Sendable () -> Int64 = { Int64((Date().timeIntervalSince1970 * 1000).rounded(.down)) }
    ) {
        self.repository = repository
        self.now = now
    }

    public func callAsFunction(_ request: SaveWordRequest) async throws -> SaveWordResult {
        let normalized = normalizeWord(request.word)
        if normalized.isEmpty { return .empty }
        let written = try await repository.insertIfAbsent(
            SavedWord(
                word: normalized,
                sourceLang: request.sourceLang.code,
                targetLang: request.targetLang.code,
                translation: request.translation,
                bookUri: request.bookUri,
                bookTitle: request.bookTitle,
                chapterIndex: request.chapterIndex,
                paragraphIndex: request.paragraphIndex,
                contextSnippet: request.contextSnippet.takeUTF16(120),
                savedAt: now()
            )
        )
        return written ? .saved : .duplicate
    }
}

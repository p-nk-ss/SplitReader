import Foundation

/// `number` in Roman numerals; "" for 0 or less. A port of `toRoman` (ReaderDialogs.kt).
public func toRoman(_ number: Int) -> String {
    let numerals: [(Int, String)] = [
        (1000, "M"), (900, "CM"), (500, "D"), (400, "CD"), (100, "C"),
        (90, "XC"), (50, "L"), (40, "XL"), (10, "X"), (9, "IX"),
        (5, "V"), (4, "IV"), (1, "I"),
    ]
    var n = number
    var out = ""
    for (value, symbol) in numerals {
        while n >= value {
            out += symbol
            n -= value
        }
    }
    return out
}

/// The footer's progress text: `progress` (0...1) as a whole percentage, truncated as Kotlin's
/// `(progress * 100).toInt()` (0.999 is "99%"). A NaN is 0, as Kotlin's `toInt` makes it.
public func percentText(_ progress: Float) -> String {
    let percent = progress * 100
    let whole = percent.isNaN ? 0 : Int(min(max(percent, -1_000_000), 1_000_000))
    return "\(whole)%"
}

/// A chapter's title as the chapter picker shows it: `title`, or "Chapter N" (N = `index` + 1)
/// when it is blank (Kotlin: `chapter.title.ifBlank { "Chapter ${index + 1}" }`, ReaderDialogs.kt).
public func chapterTitle(_ title: String, index: Int) -> String {
    title.kotlinIsBlank ? "Chapter \(index + 1)" : title
}

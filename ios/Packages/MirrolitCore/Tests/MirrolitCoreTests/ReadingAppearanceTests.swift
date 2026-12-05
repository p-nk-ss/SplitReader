import Foundation
import Testing
@testable import MirrolitCore

/// A port of `domain/model/ReadingAppearanceTest.kt` (without the vertical split ratio and the
/// orientation lock), plus the iOS cases for hostile stored values.
@Suite struct ReadingAppearanceTests {

    private let base = ReadingAppearance.defaults

    @Test("sanitized clamps every number into its ReadingDefaults range")
    func clampsIntoRanges() {
        var low = base
        low.textSize = -5; low.lineHeight = 0; low.letterSpacing = -1; low.textIndent = -3
        low.paragraphSpacing = -1; low.horizontalMargin = 0
        low = low.sanitized()
        #expect(low.textSize == ReadingDefaults.TEXT_SIZE_RANGE.lowerBound)
        #expect(low.lineHeight == ReadingDefaults.LINE_HEIGHT_RANGE.lowerBound)
        #expect(low.letterSpacing == ReadingDefaults.LETTER_SPACING_RANGE.lowerBound)
        #expect(low.textIndent == ReadingDefaults.TEXT_INDENT_RANGE.lowerBound)
        #expect(low.paragraphSpacing == ReadingDefaults.PARAGRAPH_SPACING_RANGE.lowerBound)
        #expect(low.horizontalMargin == ReadingDefaults.HORIZONTAL_MARGIN_RANGE.lowerBound)

        var high = base
        high.textSize = 999; high.lineHeight = 99; high.letterSpacing = 99; high.textIndent = 999
        high.paragraphSpacing = 999; high.horizontalMargin = 999
        high = high.sanitized()
        #expect(high.textSize == ReadingDefaults.TEXT_SIZE_RANGE.upperBound)
        #expect(high.lineHeight == ReadingDefaults.LINE_HEIGHT_RANGE.upperBound)
        #expect(high.letterSpacing == ReadingDefaults.LETTER_SPACING_RANGE.upperBound)
        #expect(high.textIndent == ReadingDefaults.TEXT_INDENT_RANGE.upperBound)
        #expect(high.paragraphSpacing == ReadingDefaults.PARAGRAPH_SPACING_RANGE.upperBound)
        #expect(high.horizontalMargin == ReadingDefaults.HORIZONTAL_MARGIN_RANGE.upperBound)
    }

    @Test("in-range values are untouched")
    func inRangeUntouched() {
        #expect(base.sanitized() == base)
        var other = base
        other.theme = .NIGHT; other.font = .LORA; other.textSize = 21; other.lineHeight = 1.7
        other.letterSpacing = 0.5; other.textIndent = 12; other.paragraphSpacing = 30
        other.horizontalMargin = 40; other.justify = false; other.hyphenate = false
        other.showIllustrations = false; other.showTranslation = false; other.splitRatio = 0.62
        #expect(other.sanitized() == other)
    }

    @Test("sanitized clamps every number into its range")
    func clampsEachFieldAlone() {
        // One hostile number at a time: only that field changes, every other field is kept.
        let cases: [(WritableKeyPath<ReadingAppearance, Float>, Float, Float)] = [
            (\.textSize, 999, ReadingDefaults.TEXT_SIZE_RANGE.upperBound),
            (\.lineHeight, 1.0, ReadingDefaults.LINE_HEIGHT_RANGE.lowerBound),
            (\.letterSpacing, 3, ReadingDefaults.LETTER_SPACING_RANGE.upperBound),
            (\.textIndent, -1, ReadingDefaults.TEXT_INDENT_RANGE.lowerBound),
            (\.paragraphSpacing, 2, ReadingDefaults.PARAGRAPH_SPACING_RANGE.lowerBound),
            (\.horizontalMargin, 60, ReadingDefaults.HORIZONTAL_MARGIN_RANGE.upperBound),
            (\.splitRatio, 0.1, 0.3),
            (\.splitRatio, 0.9, 0.7),
        ]
        for (field, hostile, clamped) in cases {
            var input = base
            input[keyPath: field] = hostile
            var expected = base
            expected[keyPath: field] = clamped
            #expect(input.sanitized() == expected, "\(field)")
        }
    }

    @Test("a NaN or infinite number becomes its default")
    func nonFiniteBecomesDefault() {
        let fields: [(WritableKeyPath<ReadingAppearance, Float>, Float)] = [
            (\.textSize, ReadingDefaults.TEXT_SIZE),
            (\.lineHeight, ReadingDefaults.LINE_HEIGHT),
            (\.letterSpacing, ReadingDefaults.LETTER_SPACING),
            (\.textIndent, ReadingDefaults.TEXT_INDENT),
            (\.paragraphSpacing, ReadingDefaults.PARAGRAPH_SPACING),
            (\.horizontalMargin, ReadingDefaults.HORIZONTAL_MARGIN),
            (\.splitRatio, ReadingDefaults.SPLIT_RATIO),
        ]
        var start = base
        start.textSize = 20; start.lineHeight = 1.8; start.letterSpacing = 1; start.textIndent = 10
        start.paragraphSpacing = 10; start.horizontalMargin = 10; start.splitRatio = 0.4
        for (field, fallback) in fields {
            for hostile in [Float.nan, .infinity, -.infinity] {
                var input = start
                input[keyPath: field] = hostile
                #expect(input.sanitized()[keyPath: field] == fallback, "\(field) \(hostile)")
            }
        }
    }

    @Test("theme names migrate DEFAULT and unknowns to PAPER")
    func themeNames() {
        #expect(ReadingAppearance.themeFromName("DEFAULT") == .PAPER)
        #expect(ReadingAppearance.themeFromName("nonsense") == .PAPER)
        #expect(ReadingAppearance.themeFromName(nil) == .PAPER)
        #expect(ReadingAppearance.themeFromName("NIGHT") == .NIGHT)
    }

    @Test("unknown font names fall back to the default font")
    func fontNames() {
        #expect(ReadingAppearance.fontFromName("nope") == ReadingAppearance.fontFromName(ReadingDefaults.READING_FONT))
        #expect(ReadingAppearance.fontFromName("MONO") == .MONO)
    }

    @Test("an unknown or legacy theme name is Paper, an unknown font is Serif")
    func unknownNames() {
        #expect(ReadingAppearance.themeFromName("night") == .PAPER) // names are exact, as on Android
        #expect(ReadingAppearance.themeFromName("") == .PAPER)
        #expect(ReadingAppearance.themeFromName("SEPIA") == .SEPIA)
        #expect(ReadingAppearance.themeFromName("AMOLED") == .AMOLED)
        #expect(ReadingAppearance.fontFromName(nil) == .SERIF)
        #expect(ReadingAppearance.fontFromName("Garamond") == .SERIF) // a display name is not a stored name
        #expect(ReadingAppearance.fontFromName("EB_GARAMOND") == .EB_GARAMOND)
    }

    @Test("defaults follow ReadingDefaults")
    func defaultsFollowReadingDefaults() {
        let d = ReadingAppearance.defaults
        #expect(d.theme == .PAPER)
        #expect(d.font == .SERIF)
        #expect(d.textSize == ReadingDefaults.TEXT_SIZE)
        #expect(d.lineHeight == ReadingDefaults.LINE_HEIGHT)
        #expect(d.letterSpacing == ReadingDefaults.LETTER_SPACING)
        #expect(d.textIndent == ReadingDefaults.TEXT_INDENT)
        #expect(d.paragraphSpacing == ReadingDefaults.PARAGRAPH_SPACING)
        #expect(d.horizontalMargin == ReadingDefaults.HORIZONTAL_MARGIN)
        #expect(d.justify == ReadingDefaults.JUSTIFY_TEXT)
        #expect(d.hyphenate == ReadingDefaults.HYPHENATE)
        #expect(d.showIllustrations == ReadingDefaults.SHOW_ILLUSTRATIONS)
        #expect(d.showTranslation == ReadingDefaults.SHOW_TRANSLATION)
        #expect(d.splitRatio == ReadingDefaults.SPLIT_RATIO)
    }

    @Test("ReadingDefaults carries Android's values, and hyphenation on")
    func defaultValues() {
        #expect(ReadingDefaults.TEXT_SIZE == 16)
        #expect(ReadingDefaults.LINE_HEIGHT == 1.5)
        #expect(ReadingDefaults.LETTER_SPACING == 0)
        #expect(ReadingDefaults.TEXT_INDENT == 0)
        #expect(ReadingDefaults.PARAGRAPH_SPACING == 18)
        #expect(ReadingDefaults.HORIZONTAL_MARGIN == 32)
        #expect(ReadingDefaults.JUSTIFY_TEXT == true)
        #expect(ReadingDefaults.SHOW_ILLUSTRATIONS == true)
        #expect(ReadingDefaults.HYPHENATE == true)
        #expect(ReadingDefaults.SHOW_TRANSLATION == true)
        #expect(ReadingDefaults.SPLIT_RATIO == 0.5)
        #expect(ReadingDefaults.SPLIT_RATIO_RANGE == 0.3...0.7)
        #expect(ReadingDefaults.READING_FONT == "SERIF")
        #expect(ReadingDefaults.TEXT_SIZE_RANGE == 14...30)
        #expect(ReadingDefaults.LINE_HEIGHT_RANGE == 1.2...2.0)
        #expect(ReadingDefaults.LETTER_SPACING_RANGE == 0...2)
        #expect(ReadingDefaults.TEXT_INDENT_RANGE == 0...48)
        #expect(ReadingDefaults.PARAGRAPH_SPACING_RANGE == 4...48)
        #expect(ReadingDefaults.HORIZONTAL_MARGIN_RANGE == 4...48)
    }

    @Test("fonts and themes are Android's, in Android's order, with its display names")
    func enumsMatchAndroid() {
        #expect(ReaderThemeKey.allCases.map(\.rawValue) == ["PAPER", "SEPIA", "NIGHT", "AMOLED"])
        #expect(ReadingFont.allCases.map(\.rawValue) == [
            "SERIF", "SANS", "MONO", "NEWSREADER", "LITERATA", "LORA", "MERRIWEATHER",
            "EB_GARAMOND", "INTER", "LEXEND", "ATKINSON", "FIRA_CODE",
        ])
        #expect(ReadingFont.allCases.map(\.displayName) == [
            "Serif", "Sans", "Mono", "Newsreader", "Literata", "Lora", "Merriweather",
            "Garamond", "Inter", "Lexend", "Atkinson", "Fira Code",
        ])
    }
}

import Foundation

/// The user-selectable reading palette. A port of `ReaderThemeKey.kt`; the raw values are the
/// stored names.
public enum ReaderThemeKey: String, CaseIterable, Sendable {
    case PAPER, SEPIA, NIGHT, AMOLED
}

/// The reading typeface. A port of `ReadingFont.kt`: the first three are system families, the rest
/// bundled fonts. The raw values are the stored names.
public enum ReadingFont: String, CaseIterable, Sendable {
    case SERIF, SANS, MONO, NEWSREADER, LITERATA, LORA, MERRIWEATHER, EB_GARAMOND, INTER, LEXEND, ATKINSON, FIRA_CODE

    public var displayName: String {
        switch self {
        case .SERIF: "Serif"
        case .SANS: "Sans"
        case .MONO: "Mono"
        case .NEWSREADER: "Newsreader"
        case .LITERATA: "Literata"
        case .LORA: "Lora"
        case .MERRIWEATHER: "Merriweather"
        case .EB_GARAMOND: "Garamond"
        case .INTER: "Inter"
        case .LEXEND: "Lexend"
        case .ATKINSON: "Atkinson"
        case .FIRA_CODE: "Fira Code"
        }
    }
}

/// The single source of reader defaults and clamp ranges. A port of the part of
/// `ReadingDefaults.kt` the reader and read-aloud use (no vertical split ratio or tablet width), plus
/// `HYPHENATE`, which Android does not have.
public enum ReadingDefaults {
    public static let LINE_HEIGHT: Float = 1.5
    public static let SHOW_ILLUSTRATIONS = true
    public static let HORIZONTAL_MARGIN: Float = 32
    public static let TEXT_SIZE: Float = 16
    public static let READING_FONT = "SERIF"
    public static let PARAGRAPH_SPACING: Float = 18
    public static let LETTER_SPACING: Float = 0
    public static let TEXT_INDENT: Float = 0
    public static let JUSTIFY_TEXT = true
    /// iOS only: break long words at line ends.
    public static let HYPHENATE = true
    /// Android: `SHOW_TRANSLATION`.
    public static let SHOW_TRANSLATION = true
    /// Android: `SPLIT_RATIO` (the share of the width the original column takes).
    public static let SPLIT_RATIO: Float = 0.5
    /// The read-aloud speech rate (×1 = the system's normal speed, see `SpeechTuning`).
    public static let TTS_RATE: Float = 1.0
    /// The read-aloud pitch multiplier.
    public static let TTS_PITCH: Float = 1.0

    public static let TEXT_SIZE_RANGE: ClosedRange<Float> = 14...30
    public static let HORIZONTAL_MARGIN_RANGE: ClosedRange<Float> = 4...48
    public static let LINE_HEIGHT_RANGE: ClosedRange<Float> = 1.2...2.0
    public static let LETTER_SPACING_RANGE: ClosedRange<Float> = 0...2
    public static let TEXT_INDENT_RANGE: ClosedRange<Float> = 0...48
    public static let PARAGRAPH_SPACING_RANGE: ClosedRange<Float> = 4...48
    public static let SPLIT_RATIO_RANGE: ClosedRange<Float> = 0.3...0.7
    public static let TTS_RATE_RANGE: ClosedRange<Float> = 0.5...2.0
    public static let TTS_PITCH_RANGE: ClosedRange<Float> = 0.5...2.0
}

/// Everything that controls how the reading pane looks. A port of `ReadingAppearance.kt` without
/// the vertical split ratio and the orientation lock (iOS has the system's),
/// plus `hyphenate`. `sanitized()` is the only place bounds are applied.
public struct ReadingAppearance: Equatable, Sendable {
    public var theme: ReaderThemeKey
    public var font: ReadingFont
    public var textSize: Float
    public var lineHeight: Float
    public var letterSpacing: Float
    public var textIndent: Float
    public var paragraphSpacing: Float
    public var horizontalMargin: Float
    public var justify: Bool
    public var hyphenate: Bool
    public var showIllustrations: Bool
    public var showTranslation: Bool
    /// The share of the width the original column takes, in `ReadingDefaults.SPLIT_RATIO_RANGE`.
    public var splitRatio: Float

    public init(
        theme: ReaderThemeKey,
        font: ReadingFont,
        textSize: Float,
        lineHeight: Float,
        letterSpacing: Float,
        textIndent: Float,
        paragraphSpacing: Float,
        horizontalMargin: Float,
        justify: Bool,
        hyphenate: Bool,
        showIllustrations: Bool,
        showTranslation: Bool,
        splitRatio: Float
    ) {
        self.theme = theme
        self.font = font
        self.textSize = textSize
        self.lineHeight = lineHeight
        self.letterSpacing = letterSpacing
        self.textIndent = textIndent
        self.paragraphSpacing = paragraphSpacing
        self.horizontalMargin = horizontalMargin
        self.justify = justify
        self.hyphenate = hyphenate
        self.showIllustrations = showIllustrations
        self.showTranslation = showTranslation
        self.splitRatio = splitRatio
    }

    /// Every number clamped into its `ReadingDefaults` range; a NaN or infinite one (a hostile
    /// stored value) becomes that field's default.
    public func sanitized() -> ReadingAppearance {
        var out = self
        out.textSize = Self.clamp(textSize, ReadingDefaults.TEXT_SIZE_RANGE, ReadingDefaults.TEXT_SIZE)
        out.lineHeight = Self.clamp(lineHeight, ReadingDefaults.LINE_HEIGHT_RANGE, ReadingDefaults.LINE_HEIGHT)
        out.letterSpacing = Self.clamp(letterSpacing, ReadingDefaults.LETTER_SPACING_RANGE, ReadingDefaults.LETTER_SPACING)
        out.textIndent = Self.clamp(textIndent, ReadingDefaults.TEXT_INDENT_RANGE, ReadingDefaults.TEXT_INDENT)
        out.paragraphSpacing = Self.clamp(paragraphSpacing, ReadingDefaults.PARAGRAPH_SPACING_RANGE, ReadingDefaults.PARAGRAPH_SPACING)
        out.horizontalMargin = Self.clamp(horizontalMargin, ReadingDefaults.HORIZONTAL_MARGIN_RANGE, ReadingDefaults.HORIZONTAL_MARGIN)
        out.splitRatio = Self.clamp(splitRatio, ReadingDefaults.SPLIT_RATIO_RANGE, ReadingDefaults.SPLIT_RATIO)
        return out
    }

    private static func clamp(_ value: Float, _ range: ClosedRange<Float>, _ fallback: Float) -> Float {
        value.isFinite ? min(max(value, range.lowerBound), range.upperBound) : fallback
    }

    /// First-launch appearance: every field from `ReadingDefaults`, theme PAPER.
    public static let defaults = ReadingAppearance(
        theme: .PAPER,
        font: fontFromName(ReadingDefaults.READING_FONT),
        textSize: ReadingDefaults.TEXT_SIZE,
        lineHeight: ReadingDefaults.LINE_HEIGHT,
        letterSpacing: ReadingDefaults.LETTER_SPACING,
        textIndent: ReadingDefaults.TEXT_INDENT,
        paragraphSpacing: ReadingDefaults.PARAGRAPH_SPACING,
        horizontalMargin: ReadingDefaults.HORIZONTAL_MARGIN,
        justify: ReadingDefaults.JUSTIFY_TEXT,
        hyphenate: ReadingDefaults.HYPHENATE,
        showIllustrations: ReadingDefaults.SHOW_ILLUSTRATIONS,
        showTranslation: ReadingDefaults.SHOW_TRANSLATION,
        splitRatio: ReadingDefaults.SPLIT_RATIO
    )

    /// Stored theme name -> key: "DEFAULT", unknown names and nil -> PAPER. The only theme migration.
    public static func themeFromName(_ name: String?) -> ReaderThemeKey {
        ReaderThemeKey.allCases.first { $0.rawValue == name } ?? .PAPER
    }

    /// Stored font name -> font: unknown or nil -> the default font.
    public static func fontFromName(_ name: String?) -> ReadingFont {
        ReadingFont.allCases.first { $0.rawValue == name }
            ?? ReadingFont.allCases.first { $0.rawValue == ReadingDefaults.READING_FONT }!
    }
}

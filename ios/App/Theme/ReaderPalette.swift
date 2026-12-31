import MirrolitCore
import UIKit

/// The colours of one reading theme: a port of `ReaderPalette` (`ReaderTheme.kt`) with the hex
/// values of `Color.kt` (sRGB approximations of the design mock's oklch values). There is no bar
/// colour: bars use `bg2`, the progress track `bg3` filled with `accent`. `ink4` is decorative only
/// (dividers, ticks), never readable text.
struct ReaderPalette: Sendable {
    let key: ReaderThemeKey
    let displayName: String
    let bg, bg2, bg3, edge, rule, ink, ink2, ink3, ink4, accent, accentSoft, moss, mossSoft: UIColor
    let isDark: Bool

    /// Text and symbols on an `accent` ground (a selected pill, a chip, a filled button): white on the
    /// light palettes (`bg` on Paper's accent read 3.95:1; white reads 4.52:1), `bg` on the dark ones
    /// (white on their light accent would read 2.6:1). The user's answer of 2026-12-19; Android puts
    /// `bg` on every palette. The one place this pairing is decided.
    var onAccent: UIColor { isDark ? bg : .white }

    /// Text and symbols of a button that deletes, on `bg`, `bg2` and `bg3`. Android's `ErrorTone` (#9E3B2A) is
    /// one colour for every palette and reads 2.5:1 on the dark ones; the system's red reads 3.1:1 on Paper.
    var danger: UIColor { isDark ? Self.rgb(0xF28B7C) : Self.rgb(0x8F2F22) }

    static func of(_ key: ReaderThemeKey) -> ReaderPalette {
        switch key {
        case .PAPER: paper
        case .SEPIA: sepia
        case .NIGHT: night
        case .AMOLED: amoled
        }
    }

    private static let paper = ReaderPalette(
        key: .PAPER, displayName: "Paper",
        bg: rgb(0xF5EFE3), bg2: rgb(0xEFE7D7), bg3: rgb(0xE5DAC4), edge: rgb(0xD2C5AB), rule: rgb(0xBBAB8E),
        ink: rgb(0x2A2218), ink2: rgb(0x544531), ink3: rgb(0x6B5C44), ink4: rgb(0xB3A790),
        accent: rgb(0xB85D2D), accentSoft: rgb(0xF0D2BB), moss: rgb(0x5B7A52), mossSoft: rgb(0xD8E2C8),
        isDark: false)

    private static let sepia = ReaderPalette(
        key: .SEPIA, displayName: "Sepia",
        bg: rgb(0xEFE0C2), bg2: rgb(0xE9D7B3), bg3: rgb(0xDDC79A), edge: rgb(0xC8AD7D), rule: rgb(0xB59B6A),
        ink: rgb(0x3A2A1B), ink2: rgb(0x624A30), ink3: rgb(0x6E5839), ink4: rgb(0xAE957A),
        accent: rgb(0xA34A1F), accentSoft: rgb(0xE5BFA3), moss: rgb(0x587047), mossSoft: rgb(0xD0DCB5),
        isDark: false)

    private static let night = ReaderPalette(
        key: .NIGHT, displayName: "Night",
        bg: rgb(0x15171F), bg2: rgb(0x1B1E28), bg3: rgb(0x272A36), edge: rgb(0x323545), rule: rgb(0x323545),
        ink: rgb(0xEEEAE0), ink2: rgb(0xC8C2B4), ink3: rgb(0x969080), ink4: rgb(0x646055),
        accent: rgb(0xE08B5A), accentSoft: rgb(0x50321E), moss: rgb(0xA1C397), mossSoft: rgb(0x3A4A36),
        isDark: true)

    private static let amoled = ReaderPalette(
        key: .AMOLED, displayName: "AMOLED",
        bg: rgb(0x000000), bg2: rgb(0x111111), bg3: rgb(0x1D1D1D), edge: rgb(0x2A2A2A), rule: rgb(0x2A2A2A),
        ink: rgb(0xE8E4DC), ink2: rgb(0xBFBAAF), ink3: rgb(0x8E897E), ink4: rgb(0x5A5750),
        accent: rgb(0xE08F5C), accentSoft: rgb(0x3A2418), moss: rgb(0xA1C397), mossSoft: rgb(0x1E2C1A),
        isDark: true)

    /// An opaque sRGB colour from 0xRRGGBB.
    private static func rgb(_ hex: UInt32) -> UIColor {
        UIColor(
            red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

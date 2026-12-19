import MirrolitCore
import Testing
import UIKit
@testable import Mirrolit

/// The four palettes against Android's `Color.kt` hex table (notes §5), typed here a second time on
/// purpose: a mistyped colour in `ReaderPalette` has to disagree with this copy.
struct ReaderPaletteTests {
    // Columns: bg, bg2, bg3, edge, rule, ink, ink2, ink3, ink4, accent, accentSoft, moss, mossSoft.
    static let table: [(ReaderThemeKey, String, [UInt32], Bool)] = [
        (.PAPER, "Paper", [0xF5EFE3, 0xEFE7D7, 0xE5DAC4, 0xD2C5AB, 0xBBAB8E, 0x2A2218, 0x544531, 0x6B5C44,
                           0xB3A790, 0xB85D2D, 0xF0D2BB, 0x5B7A52, 0xD8E2C8], false),
        (.SEPIA, "Sepia", [0xEFE0C2, 0xE9D7B3, 0xDDC79A, 0xC8AD7D, 0xB59B6A, 0x3A2A1B, 0x624A30, 0x6E5839,
                           0xAE957A, 0xA34A1F, 0xE5BFA3, 0x587047, 0xD0DCB5], false),
        (.NIGHT, "Night", [0x15171F, 0x1B1E28, 0x272A36, 0x323545, 0x323545, 0xEEEAE0, 0xC8C2B4, 0x969080,
                           0x646055, 0xE08B5A, 0x50321E, 0xA1C397, 0x3A4A36], true),
        (.AMOLED, "AMOLED", [0x000000, 0x111111, 0x1D1D1D, 0x2A2A2A, 0x2A2A2A, 0xE8E4DC, 0xBFBAAF, 0x8E897E,
                             0x5A5750, 0xE08F5C, 0x3A2418, 0xA1C397, 0x1E2C1A], true),
    ]

    @Test("every colour of the four palettes is the Android hex", arguments: table.indices)
    func colours(_ row: Int) {
        let (key, name, hexes, isDark) = Self.table[row]
        let p = ReaderPalette.of(key)
        #expect(p.key == key)
        #expect(p.displayName == name)
        #expect(p.isDark == isDark)
        let colours = [p.bg, p.bg2, p.bg3, p.edge, p.rule, p.ink, p.ink2, p.ink3, p.ink4, p.accent, p.accentSoft,
                       p.moss, p.mossSoft]
        let names = ["bg", "bg2", "bg3", "edge", "rule", "ink", "ink2", "ink3", "ink4", "accent", "accentSoft",
                     "moss", "mossSoft"]
        for (i, colour) in colours.enumerated() {
            #expect(hex(colour) == hexes[i], "\(key) \(names[i]): \(String(hex(colour), radix: 16))")
        }
    }

    @Test("Night and AMOLED are dark, Paper and Sepia light")
    func darkness() {
        #expect(ReaderThemeKey.allCases.filter { ReaderPalette.of($0).isDark } == [.NIGHT, .AMOLED])
    }

    /// The user's answer of 2026-12-19: text on the accent is white on a light palette, bg on a dark one.
    @Test("onAccent: white on Paper and Sepia, the palette's bg on Night and AMOLED", arguments: table.indices)
    func onAccent(_ row: Int) {
        let key = Self.table[row].0
        let p = ReaderPalette.of(key)
        let expected: UInt32 = switch key {
        case .PAPER, .SEPIA: 0xFFFFFF
        case .NIGHT: 0x15171F
        case .AMOLED: 0x000000
        }
        #expect(hex(p.onAccent) == expected, "\(key): \(String(hex(p.onAccent), radix: 16))")
        // Reads better on the accent than the bg did (Paper: 3.95:1 before).
        #expect(contrast(p.onAccent, p.accent) >= contrast(p.bg, p.accent), "\(key)")
        #expect(contrast(p.onAccent, p.accent) >= 4.5, "\(key): \(contrast(p.onAccent, p.accent))")
    }

    /// WCAG contrast ratio of two opaque colours.
    private func contrast(_ a: UIColor, _ b: UIColor) -> Double {
        func luminance(_ c: UIColor) -> Double {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, al: CGFloat = 0
            c.getRed(&r, green: &g, blue: &b, alpha: &al)
            func linear(_ v: CGFloat) -> Double {
                let v = Double(v)
                return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
        }
        let (la, lb) = (luminance(a), luminance(b))
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    /// The colour as 0xRRGGBB in sRGB, alpha 1 required.
    private func hex(_ colour: UIColor) -> UInt32 {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard colour.getRed(&r, green: &g, blue: &b, alpha: &a), a == 1 else { return 0xFFFF_FFFF }
        func byte(_ c: CGFloat) -> UInt32 { UInt32((c * 255).rounded()) }
        return byte(r) << 16 | byte(g) << 8 | byte(b)
    }
}

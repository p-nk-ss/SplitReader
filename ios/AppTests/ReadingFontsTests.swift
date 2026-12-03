import CoreText
import MirrolitCore
import Testing
import UIKit
@testable import Mirrolit

/// The twelve reading fonts resolve to their own faces at weight 400, and the chrome fonts to
/// Newsreader and JetBrains Mono.
struct ReadingFontsTests {
    static let wght = 2003265652

    /// The bundled faces: the font, its file in the app bundle.
    static let bundled: [(ReadingFont, String)] = [
        (.NEWSREADER, "newsreader"), (.LITERATA, "literata"), (.LORA, "lora"), (.MERRIWEATHER, "merriweather"),
        (.EB_GARAMOND, "ebgaramond"), (.INTER, "inter"), (.LEXEND, "lexend"), (.ATKINSON, "atkinson"),
        (.FIRA_CODE, "firacode"),
    ]

    @Test("a bundled reading font is the family of its file", arguments: bundled.indices)
    func bundledFamily(_ i: Int) throws {
        let (font, file) = Self.bundled[i]
        let url = try #require(Bundle.main.url(forResource: file, withExtension: "ttf"), "\(file).ttf not bundled")
        let fileFont = try #require((CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor])?.first)
        let expected = CTFontCopyFamilyName(CTFontCreateWithFontDescriptor(fileFont, 16, nil)) as String
        let ui = font.uiFont(size: 16)
        #expect(CTFontCopyFamilyName(ui as CTFont) as String == expected)
        #expect(ui.familyName != UIFont.systemFont(ofSize: 16).familyName)
        #expect(ui.pointSize == 16)
    }

    @Test("a bundled reading font is drawn at weight 400, not its file's default instance", arguments: bundled.indices)
    func bundledWeight(_ i: Int) {
        let font = Self.bundled[i].0.uiFont(size: 16)
        #expect(weight(of: font) == 400, "\(Self.bundled[i].0)")
    }

    @Test("Serif is the system serif (New York), Sans the system font, Mono the system monospaced font")
    func systemFaces() {
        let system = UIFont.systemFont(ofSize: 16)
        let serif = ReadingFont.SERIF.uiFont(size: 16)
        let sans = ReadingFont.SANS.uiFont(size: 16)
        let mono = ReadingFont.MONO.uiFont(size: 16)
        #expect(sans.familyName == system.familyName)
        #expect(serif.familyName != system.familyName)
        #expect(serif.fontName.contains("NewYork"), "\(serif.fontName)")
        #expect(mono.familyName != system.familyName)
        #expect(mono.familyName.contains("Mono"), "\(mono.familyName)")
        for font in [serif, sans, mono] {
            #expect(font.pointSize == 16)
            #expect(!font.fontDescriptor.symbolicTraits.contains(.traitBold))
        }
    }

    @Test("the twelve reading fonts are twelve different faces")
    func allDifferent() {
        let names = Set(ReadingFont.allCases.map { $0.uiFont(size: 16).familyName })
        #expect(names.count == 12, "\(names)")
    }

    @Test("the chrome serif is Newsreader at the asked weight, its italic from the italic file")
    func chromeSerif() {
        let regular = ChromeFonts.serifUIFont(14, weight: .regular, italic: false, traits: Self.largeType)
        let medium = ChromeFonts.serifUIFont(14, weight: .medium, italic: false, traits: Self.largeType)
        let semibold = ChromeFonts.serifUIFont(28, weight: .semibold, italic: true, traits: Self.largeType)
        let italic = ChromeFonts.serifUIFont(12, weight: .regular, italic: true, traits: Self.largeType)
        for font in [regular, medium, semibold, italic] { #expect(font.familyName == "Newsreader") }
        #expect(weight(of: regular) == 400)
        #expect(weight(of: medium) == 500)
        #expect(weight(of: italic) == 400)
        #expect(italic.fontDescriptor.symbolicTraits.contains(.traitItalic))
        #expect(!regular.fontDescriptor.symbolicTraits.contains(.traitItalic))
        #expect(regular.pointSize == 14)
    }

    @Test("the chrome mono is JetBrains Mono at the asked weight")
    func chromeMono() {
        let mono = ChromeFonts.monoUIFont(11, weight: .medium, traits: Self.largeType)
        #expect(mono.familyName == "JetBrains Mono")
        #expect(weight(of: mono) == 500)
        #expect(mono.pointSize == 11)
    }

    @Test("chrome fonts follow Dynamic Type; reading fonts do not")
    func dynamicType() {
        let big = UITraitCollection(preferredContentSizeCategory: .accessibilityExtraLarge)
        #expect(ChromeFonts.serifUIFont(14, weight: .regular, italic: false, traits: big).pointSize > 20)
        #expect(ChromeFonts.monoUIFont(11, weight: .regular, traits: big).pointSize > 15)
        #expect(weight(of: ChromeFonts.monoUIFont(11, weight: .semibold, traits: big)) == 600)
    }

    static let largeType = UITraitCollection(preferredContentSizeCategory: .large)

    /// The font's `wght`: its variation when set, else the axis default; a face without the axis
    /// reads 400 when its traits say regular.
    private func weight(of font: UIFont) -> Double {
        let ct = font as CTFont
        let axes = (CTFontCopyVariationAxes(ct) as? [[String: Any]]) ?? []
        guard let axis = axes.first(where: { ($0[kCTFontVariationAxisIdentifierKey as String] as? Int) == Self.wght }) else {
            let traits = CTFontCopyTraits(ct) as? [String: Any]
            let w = traits?[kCTFontWeightTrait as String] as? Double ?? -1
            return w == 0 ? 400 : -1
        }
        let variation = CTFontCopyVariation(ct) as? [NSNumber: NSNumber]
        if let v = variation?[NSNumber(value: Self.wght)] { return v.doubleValue }
        return (axis[kCTFontVariationAxisDefaultValueKey as String] as? Double) ?? -1
    }
}

import CoreText
import MirrolitCore
import UIKit

/// The reading typefaces (a port of `ReadingFonts.kt`). Serif, Sans and Mono are the system's
/// families (New York, SF, SF Mono — Android's are Noto Serif, Roboto, Droid Sans Mono, so the
/// default look differs by platform by design); the other nine are the bundled files of
/// `app/src/main/res/font` (registered by `UIAppFonts`). Reading text is not scaled with Dynamic
/// Type: it has its own size control.
extension ReadingFont {
    /// This font at `size` points and `weight` (wght, 400 = regular: the reader body is always 400).
    /// A bundled face gets its `wght` axis set explicitly: Merriweather's and Fira Code's files
    /// default to their 300 instance, which Android never shows (Compose applies the declared 400).
    func uiFont(size: CGFloat, weight: CGFloat = 400) -> UIFont {
        switch self {
        case .SERIF: Self.system(size, weight, design: .serif)
        case .SANS: Self.system(size, weight, design: nil)
        case .MONO: Self.system(size, weight, design: .monospaced)
        default: BundledFont.font(postScriptName: bundledPostScriptName, size: size, weight: weight)
        }
    }

    /// The PostScript name of the bundled file's default instance (its `name` table, ID 6).
    private var bundledPostScriptName: String {
        switch self {
        case .SERIF, .SANS, .MONO: ""
        case .NEWSREADER: "Newsreader16pt-Regular"
        case .LITERATA: "Literata-Regular"
        case .LORA: "Lora-Regular"
        case .MERRIWEATHER: "Merriweather-Light"
        case .EB_GARAMOND: "EBGaramond-Regular"
        case .INTER: "Inter-Regular"
        case .LEXEND: "Lexend-Regular"
        case .ATKINSON: "AtkinsonHyperlegible-Regular"
        case .FIRA_CODE: "FiraCode-Light"
        }
    }

    private static func system(_ size: CGFloat, _ weight: CGFloat, design: UIFontDescriptor.SystemDesign?) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: BundledFont.systemWeight(weight))
        guard let design, let descriptor = base.fontDescriptor.withDesign(design) else { return base }
        return UIFont(descriptor: descriptor, size: size)
    }
}

/// Loads a bundled font file's face at a `wght` value.
enum BundledFont {
    /// The OpenType `wght` axis tag as Core Text's axis identifier.
    static let wghtAxis = 0x7767_6874  // 'wght' = 2003265652

    /// The face named `postScriptName` with its `wght` axis at `weight` (a face without the axis
    /// keeps its one weight). A missing font falls back to the system font, which the tests catch.
    /// `fallback` names the face, at the same weight, for letters this one has not.
    static func font(postScriptName: String, size: CGFloat, weight: CGFloat, fallback: String? = nil) -> UIFont {
        guard let base = UIFont(name: postScriptName, size: size) else {
            return UIFont.systemFont(ofSize: size, weight: systemWeight(weight))
        }
        let variation = UIFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String)
        let axes = [NSNumber(value: wghtAxis): NSNumber(value: Double(weight))]
        var descriptor = base.fontDescriptor.addingAttributes([variation: axes])
        if let fallback {
            descriptor = descriptor.addingAttributes([
                .cascadeList: [UIFontDescriptor(fontAttributes: [.name: fallback, variation: axes])]
            ])
        }
        return UIFont(descriptor: descriptor, size: size)
    }

    /// A CSS weight (100…900) as the system font's weight.
    static func systemWeight(_ weight: CGFloat) -> UIFont.Weight {
        switch weight {
        case ..<350: .light
        case ..<450: .regular
        case ..<550: .medium
        case ..<650: .semibold
        default: .bold
        }
    }
}

import SwiftUI
import UIKit

/// The app chrome's two bundled faces (Android's `Newsreader` and `JetBrainsMono`, `ReadingFonts.kt`
/// and `Type.kt`): Newsreader for titles, body and labels; JetBrains Mono for uppercase eyebrows,
/// values and badges. Unlike reading text they scale with Dynamic Type (from the `.large` size).
enum ChromeFonts {
    /// The weights Android declares: Newsreader upright 300–600, italic 400 and 500; JetBrains
    /// Mono 400–600.
    enum Weight: CGFloat, Sendable {
        case light = 300, regular = 400, medium = 500, semibold = 600
    }

    /// Newsreader at `size` (points at the `.large` text size) for the size category of `dynamicType`.
    static func serif(_ size: CGFloat, weight: Weight = .regular, italic: Bool = false, dynamicType: DynamicTypeSize = .large) -> Font {
        Font(serifUIFont(size, weight: weight, italic: italic, traits: traits(dynamicType)))
    }

    /// JetBrains Mono at `size` (points at the `.large` text size) for the size category of `dynamicType`.
    static func mono(_ size: CGFloat, weight: Weight = .regular, dynamicType: DynamicTypeSize = .large) -> Font {
        Font(monoUIFont(size, weight: weight, traits: traits(dynamicType)))
    }

    /// Newsreader as a scaled `UIFont`. Italic comes from the italic file; it has no Light, so a
    /// Light italic is drawn at 400 (Android declares italic 400 and 500 only, and falls back the same way).
    static func serifUIFont(
        _ size: CGFloat, weight: Weight, italic: Bool, traits: UITraitCollection, metrics: UIFontMetrics = .default
    ) -> UIFont {
        let font = italic
            ? BundledFont.font(postScriptName: "Newsreader16pt-Italic", size: size, weight: max(weight.rawValue, 400))
            : BundledFont.font(postScriptName: "Newsreader16pt-Regular", size: size, weight: weight.rawValue)
        return metrics.scaledFont(for: font, compatibleWith: traits)
    }

    /// JetBrains Mono as a scaled `UIFont` (no Light: it is drawn at 400).
    static func monoUIFont(_ size: CGFloat, weight: Weight, traits: UITraitCollection) -> UIFont {
        let font = BundledFont.font(postScriptName: "JetBrainsMono-Regular", size: size, weight: max(weight.rawValue, 400))
        return UIFontMetrics.default.scaledFont(for: font, compatibleWith: traits)
    }

    private static func traits(_ size: DynamicTypeSize) -> UITraitCollection {
        UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(size))
    }
}

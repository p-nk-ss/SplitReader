import MirrolitCore
import SwiftUI

/// The two sides of "EN → RU" in the top bar's chip and the footer (`ReaderChrome.kt:505-514`): the
/// book's language when it is translated, else the detected code of a language the translators lack
/// (uppercased, as Kotlin), else "?"; the translation's language, or "—" while the book is not
/// translated, so it never claims a translation.
struct LanguageBadges: Equatable {
    let source: String
    let target: String

    /// "SRC → TGT".
    var pair: String { "\(source) → \(target)" }

    static func of(translatable: Bool, source: Language?, target: Language, detection: SourceDetection) -> LanguageBadges {
        let sourceBadge: String
        if translatable, let source {
            sourceBadge = source.badge
        } else if case .unsupported(let code) = detection {
            sourceBadge = code.uppercased()
        } else {
            sourceBadge = "?"
        }
        return LanguageBadges(source: sourceBadge, target: translatable ? target.badge : "—")
    }

    /// The tab the chip opens the picker on: the translation's language, or the book's while the
    /// book is not translated (its only way to a translation).
    static func pickerTab(translatable: Bool) -> LanguagePickerTab {
        translatable ? .target : .source
    }

    @MainActor
    static func of(_ model: ReaderTranslationModel) -> LanguageBadges {
        of(translatable: model.translatable, source: model.source, target: model.target, detection: model.detection)
    }
}

/// The top bar's language chip (`LangChip`): "SRC → TGT" and a chevron in a rounded `bg` box with a
/// 1 pt edge. One line each, never cut (with a large text size the bar grows to hold it).
struct LanguageChip: View {
    let badges: LanguageBadges
    let palette: ReaderPalette
    let action: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicType

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(badges.source)
                    .font(ChromeFonts.mono(11, weight: .semibold, dynamicType: dynamicType))
                    .kerning(0.5)
                    .foregroundStyle(Color(palette.ink))
                Text("→")
                    .font(ChromeFonts.mono(11, dynamicType: dynamicType))
                    .foregroundStyle(Color(palette.ink3))
                Text(badges.target)
                    .font(ChromeFonts.mono(11, weight: .semibold, dynamicType: dynamicType))
                    .kerning(0.5)
                    .foregroundStyle(Color(palette.ink))
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color(palette.ink3))
                    .padding(.leading, 2)
            }
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(palette.bg)))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(palette.edge), lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Languages")
        .accessibilityValue(badges.pair)
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("reader:languageChip")
    }
}

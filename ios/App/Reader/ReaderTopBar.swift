import MirrolitCore
import SwiftUI

/// The reader's top bar (`ReaderChrome.kt:66-143`, without the translator, bookmark buttons): Back,
/// the title chain "title · author · CH n" on one truncating line, the language chip, Display and
/// Chapters. At least 48 pt high (it grows with the chip at a large text size), `bg2`, a 1 pt `edge`
/// line below.
struct ReaderTopBar: View {
    let title: String
    let author: String
    let chapterIndex: Int
    let palette: ReaderPalette
    /// The language chip's "SRC → TGT"; nil without a translation model (tests only).
    var languages: LanguageBadges? = nil
    var onLanguages: () -> Void = {}
    let onBack: () -> Void
    let onDisplay: () -> Void
    let onChapters: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicType

    var body: some View {
        HStack(spacing: 0) {
            ReaderBarButton.back(palette: palette, action: onBack)
            titleChain
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 4)
                .accessibilityIdentifier("reader_title")
            if let languages {
                LanguageChip(badges: languages, palette: palette, action: onLanguages)
                    .padding(.vertical, 4)
            }
            ReaderBarButton(
                symbol: "textformat.size", label: "Display", id: "reader:displaySettingsButton", palette: palette,
                action: onDisplay)
            ReaderBarButton(symbol: "list.bullet", label: "Chapters", id: "reader:chaptersButton", palette: palette, action: onChapters)
        }
        .padding(.horizontal, 4)
        .frame(minHeight: 48)
        .background(Color(palette.bg2))
        .overlay(alignment: .bottom) { Rectangle().fill(Color(palette.edge)).frame(height: 1) }
    }

    private var titleChain: Text {
        let dot = Text(" · ").font(ChromeFonts.mono(11, dynamicType: dynamicType)).foregroundStyle(Color(palette.ink3))
        let titleText = Text(title)
            .font(ChromeFonts.serif(13, weight: .medium, dynamicType: dynamicType)).foregroundStyle(Color(palette.ink))
        let authorText = Text(author)
            .font(ChromeFonts.serif(12, italic: true, dynamicType: dynamicType)).foregroundStyle(Color(palette.ink2))
        let chapter = Text(" · CH \(chapterIndex + 1)")
            .font(ChromeFonts.mono(11, dynamicType: dynamicType)).foregroundStyle(Color(palette.ink3))
        return Text("\(titleText)\(dot)\(authorText)\(chapter)")
    }

}

/// A 44 pt icon button of the reader's chrome, in the palette's `ink2`.
struct ReaderBarButton: View {
    let symbol: String
    let label: String
    let id: String
    let palette: ReaderPalette
    let action: () -> Void

    /// The reader's Back: in the top bar, and over the loading spinner (the only way out while a
    /// book loads: the navigation bar and its edge swipe are hidden).
    static func back(palette: ReaderPalette, action: @escaping () -> Void) -> ReaderBarButton {
        ReaderBarButton(symbol: "chevron.backward", label: "Back", id: "reader:backButton", palette: palette, action: action)
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .regular))
                .foregroundStyle(Color(palette.ink2))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }
}

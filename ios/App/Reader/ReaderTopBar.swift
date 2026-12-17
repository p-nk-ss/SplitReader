import MirrolitCore
import SwiftUI

/// The reader's top bar (`ReaderChrome.kt:66-143`): Back, the title chain "title · author · CH n"
/// on one truncating line, the language chip, Translator, Display, Chapters and Bookmarks. At least 48 pt high (it grows with the chip at a large text size), `bg2`, a 1 pt `edge`
/// line below.
struct ReaderTopBar: View {
    let title: String
    let author: String
    let chapterIndex: Int
    let palette: ReaderPalette
    /// The language chip's "SRC → TGT"; nil without a translation model (tests only).
    var languages: LanguageBadges? = nil
    var onLanguages: () -> Void = {}
    /// Translator: the translator picker.
    var onTranslator: () -> Void = {}
    let onBack: () -> Void
    let onDisplay: () -> Void
    let onChapters: () -> Void
    /// The paragraph on top is bookmarked: the Bookmarks button is filled.
    var isBookmarked = false
    /// Bookmarks: the Bookmarks sheet.
    var onBookmarks: () -> Void = {}

    @Environment(\.dynamicTypeSize) private var dynamicType

    /// The title keeps at least this much beside the chip; with less, the chip goes to a row of its own.
    static let titleRoom: CGFloat = 40

    var body: some View {
        // One row when the chip fits beside the buttons and `titleRoom` of title (the title's ideal
        // width is that room, it truncates in what it gets); else the chip under the row, trailing.
        ViewThatFits(in: .horizontal) {
            buttonsRow {
                if let languages {
                    LanguageChip(badges: languages, palette: palette, action: onLanguages)
                        .padding(.vertical, 4)
                }
            }
            VStack(alignment: .trailing, spacing: 0) {
                buttonsRow { EmptyView() }
                if let languages {
                    LanguageChip(badges: languages, palette: palette, action: onLanguages)
                        .padding(.horizontal, 8)
                        .padding(.bottom, 6)
                }
            }
        }
        .padding(.horizontal, 4)
        .frame(minHeight: 48)
        .background(Color(palette.bg2))
        .overlay(alignment: .bottom) { Rectangle().fill(Color(palette.edge)).frame(height: 1) }
    }

    private func buttonsRow<Chip: View>(@ViewBuilder chip: () -> Chip) -> some View {
        HStack(spacing: 0) {
            ReaderBarButton.back(palette: palette, action: onBack)
            titleChain
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(minWidth: 0, idealWidth: Self.titleRoom, maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 4)
                .accessibilityIdentifier("reader_title")
            chip()
            ReaderBarButton.translator(palette: palette, action: onTranslator)
            ReaderBarButton(
                symbol: "textformat.size", label: "Display", id: "reader:displaySettingsButton", palette: palette,
                action: onDisplay)
            ReaderBarButton(symbol: "list.bullet", label: "Chapters", id: "reader:chaptersButton", palette: palette, action: onChapters)
            ReaderBarButton.bookmarks(palette: palette, isBookmarked: isBookmarked, action: onBookmarks)
        }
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

/// A 44 pt icon button of the reader's chrome, in the palette's `ink2` unless `tint` says otherwise.
struct ReaderBarButton: View {
    let symbol: String
    let label: String
    let id: String
    let palette: ReaderPalette
    /// The icon's colour; nil: `ink2`.
    var tint: UIColor? = nil
    /// The accessibility value; nil: none.
    var value: String? = nil
    let action: () -> Void

    /// The reader's Back: in the top bar, and over the loading spinner (the only way out while a
    /// book loads: the navigation bar and its edge swipe are hidden).
    static func back(palette: ReaderPalette, action: @escaping () -> Void) -> ReaderBarButton {
        ReaderBarButton(symbol: "chevron.backward", label: "Back", id: "reader:backButton", palette: palette, action: action)
    }

    /// The top bar's Translator, between the language chip and Display: the translator picker.
    static func translator(palette: ReaderPalette, action: @escaping () -> Void) -> ReaderBarButton {
        ReaderBarButton(
            symbol: "translate", label: "Translator", id: "reader:translatorPickerButton", palette: palette, action: action)
    }

    /// The top bar's Bookmarks, after Chapters (`ReaderChrome.kt:134-141`): filled in `accent`
    /// while the paragraph on top is bookmarked, else outlined in `ink2`; the Bookmarks sheet.
    static func bookmarks(palette: ReaderPalette, isBookmarked: Bool, action: @escaping () -> Void) -> ReaderBarButton {
        ReaderBarButton(
            symbol: isBookmarked ? "bookmark.fill" : "bookmark", label: "Bookmarks", id: "reader:bookmarksButton",
            palette: palette, tint: isBookmarked ? palette.accent : palette.ink2,
            value: isBookmarked ? "Bookmarked" : nil, action: action)
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .regular))
                .foregroundStyle(Color(tint ?? palette.ink2))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(value ?? "")
        .accessibilityIdentifier(id)
    }
}

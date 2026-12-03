import MirrolitCore
import SwiftUI

/// The reader's top bar (`ReaderChrome.kt:66-143`, reading-only buttons): Back, the title chain
/// "title · author · CH n" on one truncating line, Display and Chapters. At least 48 pt high, `bg2`,
/// a 1 pt `edge` line below.
struct ReaderTopBar: View {
    let title: String
    let author: String
    let chapterIndex: Int
    let palette: ReaderPalette
    let onBack: () -> Void
    let onDisplay: () -> Void
    let onChapters: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicType

    var body: some View {
        HStack(spacing: 0) {
            button("chevron.backward", label: "Back", id: "reader:backButton", action: onBack)
            titleChain
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 4)
                .accessibilityIdentifier("reader_title")
            button("textformat.size", label: "Display", id: "reader:displaySettingsButton", action: onDisplay)
            button("list.bullet", label: "Chapters", id: "reader:chaptersButton", action: onChapters)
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

    private func button(_ symbol: String, label: String, id: String, action: @escaping () -> Void) -> some View {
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

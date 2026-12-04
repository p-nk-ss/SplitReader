import MirrolitCore
import SwiftUI

/// One row of the chapter picker (`ReaderDialogs.kt:556-620`): the Roman numeral, the title (or
/// "Chapter N" when blank) and where it lies against the chapter being read.
struct ChapterRow: Equatable, Identifiable {
    enum Place: Equatable { case earlier, current, later }

    let index: Int
    let numeral: String
    let title: String
    let place: Place

    var id: Int { index }

    /// Every chapter of `book`, against `current` (the chapter of the paragraph at the top).
    static func rows(of book: Book, current: Int) -> [ChapterRow] {
        book.chapters.enumerated().map { index, chapter in
            ChapterRow(
                index: index, numeral: toRoman(index + 1), title: chapterTitle(chapter.title, index: index),
                place: index == current ? .current : index < current ? .earlier : .later)
        }
    }
}

/// The "Chapters" sheet: the book's title in small capitals above the title, one row per chapter.
/// It opens scrolled to the current chapter (Android opens at the top). A tap selects and closes.
struct ChapterPickerSheet: View {
    let book: Book
    let current: Int
    let palette: ReaderPalette
    let onSelect: (Int) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicType

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text(book.title.uppercased())
                    .font(ChromeFonts.mono(11, dynamicType: dynamicType))
                    .kerning(0.5)
                    .foregroundStyle(Color(palette.ink3))
                    .lineLimit(1)
                Text("Chapters")
                    .font(ChromeFonts.serif(24, weight: .medium, dynamicType: dynamicType))
                    .foregroundStyle(Color(palette.ink))
                    .accessibilityAddTraits(.isHeader)
            }
            .padding(.horizontal, 28)
            .padding(.top, 24)
            .padding(.bottom, 16)
            Rectangle().fill(Color(palette.edge)).frame(height: 1)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(ChapterRow.rows(of: book, current: current)) { row in
                            rowView(row)
                        }
                    }
                    .padding(.horizontal, 28)
                    .padding(.bottom, 12)
                }
                .onAppear { proxy.scrollTo(current, anchor: .center) }
            }
        }
        .background(Color(palette.bg))
    }

    private func rowView(_ row: ChapterRow) -> some View {
        Button {
            onSelect(row.index)
            dismiss()
        } label: {
            HStack(spacing: 12) {
                Text(row.numeral)
                    .font(ChromeFonts.serif(18, italic: true, dynamicType: dynamicType))
                    .foregroundStyle(Color(numeralColor(row.place)))
                    .frame(width: 40, alignment: .leading)
                Text(row.title)
                    .font(ChromeFonts.serif(15, dynamicType: dynamicType))
                    .foregroundStyle(Color(row.place == .earlier ? palette.ink3 : palette.ink))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .multilineTextAlignment(.leading)
                trailing(row.place)
            }
            .padding(.vertical, 14)
            .padding(.horizontal, 4)
            .contentShape(Rectangle())
            .overlay(alignment: .bottom) { Rectangle().fill(Color(palette.edge)).frame(height: 1) }
        }
        .buttonStyle(.plain)
        .id(row.index)
        .accessibilityIdentifier("reader:chapterRow:\(row.index)")
        .accessibilityAddTraits(row.place == .current ? .isSelected : [])
    }

    private func numeralColor(_ place: ChapterRow.Place) -> UIColor {
        switch place {
        case .current: palette.accent
        case .earlier: palette.ink3
        case .later: palette.ink2
        }
    }

    @ViewBuilder
    private func trailing(_ place: ChapterRow.Place) -> some View {
        switch place {
        case .current:
            Text("READING")
                .font(ChromeFonts.mono(11, dynamicType: dynamicType))
                .kerning(0.3)
                .foregroundStyle(Color(palette.accent))
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 3).fill(Color(palette.accentSoft)))
        case .earlier:
            Image(systemName: "checkmark")
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(Color(palette.moss))
                .frame(width: 16, height: 16)
                .accessibilityHidden(true)
        case .later:
            Spacer().frame(width: 24)
        }
    }
}

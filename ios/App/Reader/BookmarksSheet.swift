import MirrolitCore
import SwiftUI

/// The "Bookmarks" sheet (`ReaderDialogs.kt:621-730`), laid out as the Chapters sheet: the book's
/// title in small capitals above the title, the toggle row for the paragraph on top, then the
/// book's bookmarks — only they scroll. A tap on the toggle or on a row's × leaves the sheet open;
/// a tap on a row jumps there and closes it. A row's trailing swipe offers "Delete", which does
/// what its × does (`onRemove`; the user's answer of 2026-12-19): the rows are a plain `List` for it
/// (SwiftUI's swipe actions exist only there), drawn as before — the sheet's background, no system
/// separators (each row keeps its own 1 pt rule), 28 pt sides.
///
/// Differs from Android (the plan's "Differs from Android" 5): a system sheet with no close button
/// (a drag, a tap outside on the iPad, or a tap on a bookmark closes it); SF Symbols for the icons.
struct BookmarksSheet: View {
    static let emptyText = "No bookmarks yet. Tap \u{201C}Bookmark this page\u{201D} to add one."

    let bookTitle: String
    let rows: [BookmarkRow]
    let isCurrentBookmarked: Bool
    let palette: ReaderPalette
    let onToggle: () -> Void
    let onRemove: (_ chapter: Int, _ paragraph: Int) -> Void
    let onJump: (_ chapter: Int, _ paragraph: Int) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicType

    init(
        bookTitle: String, rows: [BookmarkRow], isCurrentBookmarked: Bool, palette: ReaderPalette,
        onToggle: @escaping () -> Void, onRemove: @escaping (_ chapter: Int, _ paragraph: Int) -> Void,
        onJump: @escaping (_ chapter: Int, _ paragraph: Int) -> Void
    ) {
        self.bookTitle = bookTitle
        self.rows = rows
        self.isCurrentBookmarked = isCurrentBookmarked
        self.palette = palette
        self.onToggle = onToggle
        self.onRemove = onRemove
        self.onJump = onJump
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text(bookTitle.uppercased())
                    .font(ChromeFonts.mono(11, dynamicType: dynamicType))
                    .kerning(0.5)
                    .foregroundStyle(Color(palette.ink3))
                    .lineLimit(1)
                Text("Bookmarks")
                    .font(ChromeFonts.serif(24, weight: .medium, dynamicType: dynamicType))
                    .foregroundStyle(Color(palette.ink))
                    .accessibilityAddTraits(.isHeader)
            }
            .padding(.horizontal, 28)
            .padding(.top, 24)
            .padding(.bottom, 16)
            toggleRow
                .padding(.horizontal, 28)
                .padding(.bottom, 16)
            Rectangle().fill(Color(palette.edge)).frame(height: 1)
            if rows.isEmpty {
                Text(Self.emptyText)
                    .font(ChromeFonts.serif(13, italic: true, dynamicType: dynamicType))
                    .foregroundStyle(Color(palette.ink3))
                    .padding(.horizontal, 28)
                    .padding(.vertical, 16)
                    .accessibilityIdentifier("bookmarks_empty")
            } else {
                List {
                    ForEach(rows) { row in
                        rowView(row)
                            .listRowInsets(EdgeInsets(top: 0, leading: 28, bottom: 0, trailing: 28))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color(palette.bg))
                            .swipeActions(edge: .trailing) {
                                // Not the destructive role: it animates the row away before the
                                // write, and a failed remove would leave it hidden. The row goes
                                // when the bookmark does.
                                Button("Delete") {
                                    onRemove(row.chapterIndex, row.paragraphIndex)
                                }
                                .tint(.red)
                            }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .contentMargins(.bottom, 12, for: .scrollContent)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color(palette.bg))
    }

    /// "Bookmark this page" / "Remove bookmark here" for the paragraph on top.
    private var toggleRow: some View {
        let text = isCurrentBookmarked ? "Remove bookmark here" : "Bookmark this page"
        let shape = RoundedRectangle(cornerRadius: 10)
        return Button(action: onToggle) {
            HStack(spacing: 8) {
                Image(systemName: isCurrentBookmarked ? "bookmark.fill" : "bookmark")
                    .font(.system(size: 18, weight: .regular))
                    .foregroundStyle(Color(isCurrentBookmarked ? palette.accent : palette.ink2))
                    .accessibilityHidden(true)
                Text(text)
                    .font(ChromeFonts.serif(15, weight: .medium, dynamicType: dynamicType))
                    .foregroundStyle(Color(palette.ink))
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(Color(isCurrentBookmarked ? palette.accentSoft : palette.bg2)))
            .overlay(shape.strokeBorder(Color(isCurrentBookmarked ? palette.accent : palette.edge), lineWidth: 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(text)
        .accessibilityIdentifier("bookmarks_toggle")
    }

    private func rowView(_ row: BookmarkRow) -> some View {
        let (chapter, paragraph) = (row.chapterIndex, row.paragraphIndex)
        return HStack(spacing: 12) {
            Button {
                onJump(chapter, paragraph)
                dismiss()
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.caption)
                        .font(ChromeFonts.mono(11, dynamicType: dynamicType))
                        .kerning(0.3)
                        .foregroundStyle(Color(palette.ink3))
                    if !row.preview.isEmpty {
                        Text(row.preview)
                            .font(ChromeFonts.serif(14, dynamicType: dynamicType))
                            .foregroundStyle(Color(palette.ink))
                            .lineLimit(2)
                            .truncationMode(.tail)
                            .multilineTextAlignment(.leading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 12)
                .padding(.leading, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(row.caption)
            .accessibilityValue(row.preview)
            .accessibilityIdentifier("bookmark_row_\(chapter)_\(paragraph)")
            Button {
                onRemove(chapter, paragraph)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 16, weight: .regular))
                    .foregroundStyle(Color(palette.ink3))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove")
            .accessibilityIdentifier("bookmark_remove_\(chapter)_\(paragraph)")
        }
        .overlay(alignment: .bottom) { Rectangle().fill(Color(palette.edge)).frame(height: 1) }
    }
}

import MirrolitCore
import SwiftUI

/// One catalog book (`CatalogScreen.kt`'s `CatalogRow`): the cover, the title (two lines), the
/// author (italic, one line), the languages and `action`'s button ("Read", or "Get in browser" for a
/// book the app does not download) — a spinner while this book downloads. The whole row is the button; every row is disabled while any download runs.
///
/// VoiceOver reads the row as one element, "<title>, <author>", whose action is named as the
/// button; "Get in browser" is its hint too, as it leaves the app. The languages line is its value, and "Downloading" is added while this book downloads (Android's
/// spinner says nothing). The row is a container (`catalog_row_<listKey>`) around that one element
/// (`catalog_read_<listKey>`): the identifier of a view inside a single element would not reach
/// the accessibility tree.
struct CatalogRow: View {
    let book: CatalogBook
    let isDownloading: Bool
    let action: CatalogAction
    /// No download runs.
    let enabled: Bool
    let covers: CatalogCovers
    let palette: ReaderPalette
    let onTap: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicType
    /// "Get in browser" takes two lines, so the title keeps its room (Android's `BUTTON_TEXT_WIDTH`).
    @ScaledMetric(relativeTo: .body) private var actionWidth = 72

    var body: some View {
        Button(action: onTap) {
            // One under another at the accessibility sizes: side by side the title had a few letters a line.
            let layout = dynamicType.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
            layout {
                CatalogCoverThumb(url: book.coverUrl, covers: covers, palette: palette)
                VStack(alignment: .leading, spacing: 2) {
                    Text(book.title)
                        .chrome(.rowTitle, palette)
                        .lineLimit(dynamicType.isAccessibilitySize ? nil : 2)
                    Text(book.author)
                        .chrome(.rowSubtitle, palette, italic: true)
                        .lineLimit(dynamicType.isAccessibilitySize ? nil : 1)
                    if let languages = Self.languagesLine(book.languages) {
                        Text(languages)
                            .chrome(.eyebrow, palette)
                            .padding(.top, 2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                control
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel("\(book.title), \(book.author)")
        .accessibilityValue(Self.accessibilityValue(languages: book.languages, isDownloading: isDownloading))
        .accessibilityHint(action == .getInBrowser ? action.title : "")
        .accessibilityAction(named: action.title, onTap)
        .accessibilityIdentifier("catalog_read_\(book.listKey)")
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("catalog_row_\(book.listKey)")
    }

    /// Dimmed while another book downloads.
    private var filled: Bool { enabled || isDownloading }

    @ViewBuilder
    private var control: some View {
        ZStack {
            // The text keeps its width under the spinner, so the row does not move.
            Text(action.title)
                .chrome(filled ? .button : .quietButton, palette)
                .multilineTextAlignment(.center)
                .frame(maxWidth: dynamicType.isAccessibilitySize ? .infinity : actionWidth)
                .fixedSize(horizontal: false, vertical: true)
                .opacity(isDownloading ? 0 : 1)
            if isDownloading {
                ProgressView().controlSize(.small).tint(Color(palette.onAccent))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            Color((filled ? ChromeRole.Ground.accent : .chip).color(palette)), in: RoundedRectangle(cornerRadius: 18))
        .opacity(filled ? 1 : 0.5)
    }

    /// The languages upper-cased and joined with " · " (Kotlin `joinToString(" · ") { it.uppercase() }`);
    /// nil when the book lists none.
    static func languagesLine(_ languages: [String]) -> String? {
        languages.isEmpty ? nil : languages.map { $0.uppercased() }.joined(separator: " · ")
    }

    static func accessibilityValue(languages: [String], isDownloading: Bool) -> String {
        [languagesLine(languages), isDownloading ? "Downloading" : nil].compactMap { $0 }.joined(separator: ", ")
    }
}

/// The 44 × 64 pt cover: a book glyph until the picture arrives and when there is none. Fetched
/// when the row appears; a row scrolled away cancels its fetch.
private struct CatalogCoverThumb: View {
    let url: URL?
    let covers: CatalogCovers
    let palette: ReaderPalette

    @State private var image: UIImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4).fill(Color(palette.bg3))
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "book.closed")
                    .font(.system(size: 18))
                    .foregroundStyle(Color(palette.ink3))
            }
        }
        .frame(width: 44, height: 64)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .task(id: url) {
            image = nil
            guard let url else { return }
            image = await covers.image(url)
        }
    }
}

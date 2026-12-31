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
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                CatalogCoverThumb(url: book.coverUrl, covers: covers)
                VStack(alignment: .leading, spacing: 2) {
                    Text(book.title)
                        .font(.headline)
                        .lineLimit(2)
                    Text(book.author)
                        .font(.subheadline.italic())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    if let languages = Self.languagesLine(book.languages) {
                        Text(languages)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .padding(.top, 2)
                    }
                }
                Spacer(minLength: 8)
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

    @ViewBuilder
    private var control: some View {
        ZStack {
            // The text keeps its width under the spinner, so the row does not move.
            Text(action.title)
                .font(.footnote.weight(.semibold))
                .multilineTextAlignment(.center)
                .opacity(isDownloading ? 0 : 1)
            if isDownloading {
                ProgressView().controlSize(.small)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .foregroundStyle(enabled ? Color.accentColor : Color.secondary)
        .background(Capsule().fill(Color.accentColor.opacity(enabled || isDownloading ? 0.15 : 0.06)))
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

    @State private var image: UIImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4).fill(Color(.tertiarySystemFill))
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "book.closed")
                    .font(.system(size: 18))
                    .foregroundStyle(.secondary)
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

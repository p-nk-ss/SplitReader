import SwiftUI
import UIKit

/// A book's cover at 140×206 proportions: its cover file when it has one that decodes, otherwise a
/// generated cover.
struct BookCover: View {
    let book: BookItem

    @State private var image: UIImage?

    var body: some View {
        Color.clear
            .aspectRatio(140.0 / 206.0, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .accessibilityLabel(book.title)
                } else {
                    GeneratedCover(key: book.uri, title: book.title, author: book.author)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .shadow(color: .black.opacity(0.18), radius: 4, y: 2)
            .task(id: book.coverPath) {
                image = await Self.load(book.coverPath)
            }
    }

    /// Decodes the cover file off the main actor; nil when there is none or it does not decode.
    @concurrent
    private static func load(_ path: String?) async -> UIImage? {
        guard let path else { return nil }
        return UIImage(contentsOfFile: path)?.preparingForDisplay()
    }
}

/// A Library card (`HomeCovers.kt`'s `BookCoverCard`): the cover with its progress rule or the
/// finished badge, the title, the author and -- once started -- "NN% · CH x/y".
struct BookCoverCard: View {
    let book: BookItem

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            BookCover(book: book)
                .overlay(alignment: .bottom) {
                    if book.progress > 0 && !book.isFinished {
                        ProgressRule(progress: book.progress)
                            .frame(height: 3)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if book.isFinished {
                        Text("✓")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 22, height: 22)
                            .background(Circle().fill(Color.green))
                            .padding(4)
                            .accessibilityLabel("Finished")
                    }
                }
                .padding(.bottom, 4)
            Text(book.title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(2)
            Text("by \(book.author)")
                .font(.caption.italic())
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if book.progress > 0 {
                Text("\(percent(book.progress))% · CH \(book.lastChapterIndex + 1)/\(book.chapterCount)")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// A thin progress bar: the filled share on a muted track.
struct ProgressRule: View {
    let progress: Float

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Rectangle().fill(Color(.systemBackground).opacity(0.7))
                Rectangle().fill(Color.accentColor)
                    .frame(width: geo.size.width * CGFloat(min(max(progress, 0), 1)))
            }
        }
        .accessibilityHidden(true)
    }
}

/// Kotlin's `(progress * 100).toInt()`: truncated toward zero.
func percent(_ progress: Float) -> Int {
    Int(progress * 100)
}

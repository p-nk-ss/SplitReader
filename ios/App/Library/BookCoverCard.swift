import ImageIO
import SwiftUI
import UIKit

/// A book's cover at 140×206 proportions: its cover file when it has one that decodes, otherwise a
/// generated cover. The file is decoded at the size it is drawn (a 3000×4500 cover would take about
/// 54 MB decoded whole).
struct BookCover: View {
    let book: BookItem

    @State private var image: UIImage?
    @State private var pixelSize: CGSize = .zero
    @Environment(\.displayScale) private var displayScale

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
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                pixelSize = CGSize(
                    width: (size.width * displayScale).rounded(.up), height: (size.height * displayScale).rounded(.up))
            }
            .task(id: CoverRequest(path: book.coverPath, pixelSize: pixelSize)) {
                // Not laid out yet: nothing to size the decode by.
                guard pixelSize.width > 0, pixelSize.height > 0 else { return }
                image = await Self.load(book.coverPath, filling: pixelSize)
            }
    }

    /// What a decode depends on: another file or another cell size decodes again.
    private struct CoverRequest: Equatable {
        let path: String?
        let pixelSize: CGSize
    }

    /// Decodes the cover file off the main actor; nil when there is none or it does not decode.
    @concurrent
    private static func load(_ path: String?, filling pixels: CGSize) async -> UIImage? {
        guard let path else { return nil }
        return decode(path, filling: pixels)
    }

    /// The image at `path` decoded just large enough to fill `pixels` (scaled to fill, as it is
    /// drawn); nil when it does not decode. ImageIO decodes the reduced image directly -- the
    /// full-size bitmap is never made -- and never enlarges one smaller than asked.
    nonisolated static func decode(_ path: String, filling pixels: CGSize) -> UIImage? {
        let url = URL(fileURLWithPath: path) as CFURL
        guard let source = CGImageSourceCreateWithURL(url, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              width > 0, height > 0 else { return nil }
        // EXIF orientations 5–8 turn the image a quarter: drawn, its width is its stored height.
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let (shownWidth, shownHeight) = orientation >= 5 ? (height, width) : (width, height)
        let fill = max(pixels.width / shownWidth, pixels.height / shownHeight)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: (max(shownWidth, shownHeight) * fill).rounded(.up),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }
}

/// A Library card (`HomeCovers.kt`'s `BookCoverCard`): the cover with its progress rule or the
/// finished badge, the title, the author and -- once started -- "NN% · CH x/y". VoiceOver reads it
/// as one element (`accessibilityText`); the cover inside is hidden from it, or the title would be
/// read twice.
struct BookCoverCard: View {
    let book: BookItem
    let palette: ReaderPalette

    /// What VoiceOver reads for the card: the title, the author, the progress when it is shown, and
    /// the finished badge.
    nonisolated static func accessibilityText(_ book: BookItem) -> String {
        var parts = [book.title, "by \(book.author)"]
        if book.progress > 0 {
            parts.append("\(percent(book.progress))%, chapter \(book.lastChapterIndex + 1) of \(book.chapterCount)")
        }
        if book.isFinished { parts.append("Finished") }
        return parts.joined(separator: ", ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            BookCover(book: book)
                .accessibilityHidden(true)
                .overlay(alignment: .bottom) {
                    if book.progress > 0 && !book.isFinished {
                        ProgressRule(progress: book.progress, palette: palette)
                            .frame(height: 3)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if book.isFinished {
                        Text("✓")
                            // A mark in a fixed circle on the cover: its size does not follow the text's.
                            .chrome(.selectedBadge, palette, font: .system(size: 11, weight: .semibold))
                            .environment(\.chromeGround, .finished)
                            .frame(width: 22, height: 22)
                            .background(Circle().fill(Color(ChromeRole.Ground.finished.color(palette))))
                            .padding(4)
                            .accessibilityLabel("Finished")
                    }
                }
                .padding(.bottom, 4)
            Text(book.title)
                .chrome(.rowTitle, palette)
                .lineLimit(2)
            Text("by \(book.author)")
                .chrome(.rowSubtitle, palette, italic: true)
                .lineLimit(1)
            if book.progress > 0 {
                Text("\(percent(book.progress))% · CH \(book.lastChapterIndex + 1)/\(book.chapterCount)")
                    .chrome(.eyebrow, palette)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Self.accessibilityText(book))
    }
}

/// A thin progress bar: the filled share on a muted track.
struct ProgressRule: View {
    let progress: Float
    let palette: ReaderPalette

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Rectangle().fill(Color(palette.bg).opacity(0.7))
                Rectangle().fill(Color(palette.accent))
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

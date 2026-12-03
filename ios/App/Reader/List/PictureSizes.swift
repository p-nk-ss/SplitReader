import ImageIO
import MirrolitCore
import UIKit

/// A book picture's size and its downsampled bitmap, through ImageIO. The size comes from the
/// file's header properties (no pixel is decoded); the bitmap is decoded at most at the size it is
/// shown at. Both follow the file's EXIF orientation: a picture stored on its side (orientation
/// 5–8) reports its width and height swapped, and its bitmap is turned upright, so the box the
/// list reserves from `size(of:)` has the shape of the bitmap drawn in it.
struct PictureSizes: Sendable {
    private let read: @Sendable (String) -> PixelSize?

    init() {
        read = Self.headerSize
    }

    /// Test seam: a size reader in place of ImageIO (to observe how `ReaderContent.make` calls it).
    init(read: @escaping @Sendable (String) -> PixelSize?) {
        self.read = read
    }

    /// The picture's upright size in pixels; nil when ImageIO cannot read one: a missing or empty
    /// file, an SVG, a header cut short, a GIF cut before its first frame, no size, a zero size.
    /// A picture has a row exactly when it can be shown: a PNG or JPEG cut in its pixel data keeps
    /// its size, because ImageIO still decodes the part that is there (the rest stays blank), and
    /// bytes after a JPEG's or GIF's end are ignored (PictureSizesTests pins each case).
    func size(of path: String) -> PixelSize? {
        read(path)
    }

    /// The picture decoded upright, at most `points` × `scale` pixels on its longer side, off the
    /// main actor; nil when it cannot be decoded.
    func image(at path: String, fitting points: CGSize, scale: CGFloat) async -> UIImage? {
        let maxPixels = Int((max(points.width, points.height) * scale).rounded(.up))
        guard maxPixels > 0 else { return nil }
        let cgImage = await Task.detached(priority: .userInitiated) { () -> CGImage? in
            guard let source = Self.source(path) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixels,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }.value
        return cgImage.map { UIImage(cgImage: $0, scale: scale, orientation: .up) }
    }

    private static func source(_ path: String) -> CGImageSource? {
        // A missing file is an answer, not an ImageIO error for the console.
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        return CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, options)
    }

    private static func headerSize(_ path: String) -> PixelSize? {
        guard let source = source(path), CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              width > 0, height > 0
        else { return nil }
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        return (5...8).contains(orientation)
            ? PixelSize(width: height, height: width)
            : PixelSize(width: width, height: height)
    }
}

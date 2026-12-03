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

    /// The picture's upright size in pixels; nil when the file is missing or unreadable, an SVG
    /// (ImageIO does not read it), cut short (ImageIO does not call it complete) or zero-sized.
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
        guard let source = source(path), endsWhole(path, type: CGImageSourceGetType(source) as String?),
              CGImageSourceGetCount(source) > 0, CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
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

    /// How far from a file's end its end marker is looked for (bytes some writers append after it).
    private static let trailerWindow = 1_024

    /// Whether a PNG or JPEG file still has its end marker (PNG `IEND`, JPEG EOI `FF D9`) in its
    /// last kilobyte, and a GIF ends with its trailer byte `3B` (a lone byte, so only the last one
    /// counts). ImageIO calls a file cut in its pixel data complete as
    /// long as the header is whole (it reports the size; the decode then fails): such a picture
    /// would reserve an empty box, so it is treated as unreadable. Other types are not checked.
    private static func endsWhole(_ path: String, type: String?) -> Bool {
        let marker: [UInt8]
        switch type {
        case "public.png": marker = Array("IEND".utf8)
        case "public.jpeg": marker = [0xFF, 0xD9]
        case "com.compuserve.gif": marker = [0x3B]
        default: return true
        }
        let window = marker == [0x3B] ? 1 : trailerWindow
        guard let handle = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? handle.close() }
        guard let end = try? handle.seekToEnd() else { return false }
        let start = end > UInt64(window) ? end - UInt64(window) : 0
        guard (try? handle.seek(toOffset: start)) != nil, let tail = try? handle.readToEnd() else { return false }
        let bytes = [UInt8](tail)
        guard bytes.count >= marker.count else { return false }
        return (0...(bytes.count - marker.count)).contains { bytes[$0..<($0 + marker.count)].elementsEqual(marker) }
    }
}

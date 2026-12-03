import Foundation
import MirrolitCore
import Testing
import UIKit
import UniformTypeIdentifiers
@testable import Mirrolit

/// Picture sizes from ImageIO headers, and the downsampled decode.
struct PictureSizesTests {
    @Test("PictureSizes reads PNG, JPEG and GIF headers, returns nil for SVG, a truncated file and a missing one")
    func sizes() throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let sizes = PictureSizes()
        #expect(sizes.size(of: files.picture("a.png", width: 30, height: 20)) == PixelSize(width: 30, height: 20))
        #expect(sizes.size(of: files.picture("b.jpg", width: 40, height: 10, type: .jpeg)) == PixelSize(width: 40, height: 10))
        #expect(sizes.size(of: files.picture("c.gif", width: 7, height: 9, type: .gif)) == PixelSize(width: 7, height: 9))

        let svg = try files.file("d.svg", Data(#"<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"/>"#.utf8))
        #expect(sizes.size(of: svg) == nil)
        let whole = try Data(contentsOf: URL(fileURLWithPath: files.picture("e.png", width: 300, height: 200)))
        #expect(sizes.size(of: try files.file("cut-header.png", whole.prefix(20))) == nil)
        #expect(sizes.size(of: try files.file("empty.png", Data())) == nil)
        #expect(sizes.size(of: files.root.appendingPathComponent("missing.png").path) == nil)
    }

    /// The picture's bytes, read back.
    private static func bytes(_ path: String) throws -> Data {
        try Data(contentsOf: URL(fileURLWithPath: path))
    }

    /// Whether the picture decodes to a bitmap (it can be shown).
    private static func decodes(_ path: String) async -> Bool {
        await PictureSizes().image(at: path, fitting: CGSize(width: 100, height: 100), scale: 1) != nil
    }

    @Test("a picture has a size exactly when it can be shown: damaged and padded files, as ImageIO reads them")
    func sizeExactlyWhenShowable() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let sizes = PictureSizes()
        let size = PixelSize(width: 300, height: 200)
        let png = try Self.bytes(files.picture("n.png", width: 300, height: 200, noise: true))
        let jpeg = try Self.bytes(files.picture("n.jpg", width: 300, height: 200, type: .jpeg, noise: true))
        let gif = try Self.bytes(files.picture("n.gif", width: 300, height: 200, type: .gif, noise: true))

        // Cut in the pixel data: ImageIO decodes the part that is there (the rest blank), so a PNG
        // or a JPEG keeps its size and its row.
        let cutPNG = try files.file("cut.png", png.prefix(png.count / 2))
        #expect(sizes.size(of: cutPNG) == size)
        #expect(await Self.decodes(cutPNG))
        let cutJPEG = try files.file("cut.jpg", jpeg.prefix(jpeg.count / 2))
        #expect(sizes.size(of: cutJPEG) == size)
        #expect(await Self.decodes(cutJPEG))
        // A GIF cut before its first frame ends has no frame at all: no size, no bitmap.
        let cutGIF = try files.file("cut.gif", gif.prefix(gif.count / 2))
        #expect(sizes.size(of: cutGIF) == nil)
        #expect(await !Self.decodes(cutGIF))

        // Bytes after the end, or a missing end marker, change nothing.
        let paddedJPEG = try files.file("padded.jpg", jpeg + Data(repeating: 0x41, count: 4_096))
        #expect(sizes.size(of: paddedJPEG) == size)
        #expect(await Self.decodes(paddedJPEG))
        let jpegWithoutEnd = try files.file("no-eoi.jpg", jpeg.prefix(jpeg.count - 2))
        #expect(sizes.size(of: jpegWithoutEnd) == size)
        #expect(await Self.decodes(jpegWithoutEnd))
        let paddedGIF = try files.file("padded.gif", gif + Data([0x00]))
        #expect(sizes.size(of: paddedGIF) == size)
        #expect(await Self.decodes(paddedGIF))
        let gifWithoutTrailer = try files.file("no-trailer.gif", gif.prefix(gif.count - 1))
        #expect(sizes.size(of: gifWithoutTrailer) == size)
        #expect(await Self.decodes(gifWithoutTrailer))
    }

    @Test("a zero-sized GIF has no size")
    func zeroSized() throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        // GIF89a, a 0 × 0 screen, one 0 × 0 image, an empty LZW stream, the trailer. ImageIO reports
        // no size property for it (it cannot be made to report 0), so nil comes from the missing
        // property, not from the `width > 0` check.
        let zero = Data([
            0x47, 0x49, 0x46, 0x38, 0x39, 0x61, 0, 0, 0, 0, 0x00, 0, 0,
            0x2C, 0, 0, 0, 0, 0, 0, 0, 0, 0x00, 0x02, 0x02, 0x44, 0x01, 0x00, 0x3B,
        ])
        #expect(PictureSizes().size(of: try files.file("zero.gif", zero)) == nil)
    }

    @Test("a picture stored on its side reports its upright size, and decodes upright")
    func exifOrientation() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let path = files.picture("side.jpg", width: 40, height: 10, type: .jpeg, orientation: 6)
        let sizes = PictureSizes()
        #expect(sizes.size(of: path) == PixelSize(width: 10, height: 40))
        let image = try #require(await sizes.image(at: path, fitting: CGSize(width: 10, height: 40), scale: 1))
        #expect(image.size == CGSize(width: 10, height: 40))
    }

    @Test("the decoded bitmap of an 8000×8000 picture is no larger than its box × scale")
    func downsampled() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let path = files.picture("huge.png", width: 8000, height: 8000)
        let image = try #require(await PictureSizes().image(at: path, fitting: CGSize(width: 329, height: 329), scale: 3))
        let bitmap = try #require(image.cgImage)
        #expect(bitmap.width <= 987 && bitmap.height <= 987)
        #expect(bitmap.width >= 980)
        #expect(image.scale == 3)
    }

    @Test("a small picture is never decoded larger than its own pixels")
    func notUpscaled() async throws {
        let files = try ReaderTestFiles()
        defer { files.close() }
        let path = files.picture("small.png", width: 50, height: 20)
        let bitmap = try #require(await PictureSizes().image(at: path, fitting: CGSize(width: 50, height: 20), scale: 3)?.cgImage)
        #expect(bitmap.width == 50 && bitmap.height == 20)
    }
}

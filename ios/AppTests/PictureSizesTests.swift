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
        #expect(sizes.size(of: try files.file("cut-data.png", whole.prefix(whole.count / 2))) == nil)
        #expect(sizes.size(of: try files.file("empty.png", Data())) == nil)
        #expect(sizes.size(of: files.root.appendingPathComponent("missing.png").path) == nil)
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

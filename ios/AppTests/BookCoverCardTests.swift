import Foundation
import ImageIO
import Testing
import UIKit
@testable import Mirrolit

/// A Library card's cover is decoded at the size it is drawn, and the card reads as one
/// accessibility element.
struct BookCoverCardTests {
    @Test("a large cover is decoded at the cell's pixel size, still covering the cell")
    func largeCoverIsDownsampled() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mirrolit-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("cover.jpg")
        try largeImage(width: 3000, height: 4500).write(to: file)

        // A 140×206-point cell at 2×.
        let image = try #require(BookCover.decode(file.path, filling: CGSize(width: 280, height: 412)))
        let cg = try #require(image.cgImage)

        // About 54 MB decoded at full size; under half a megabyte here.
        #expect(cg.width <= 290 && cg.height <= 430, "\(cg.width)×\(cg.height)")
        // Filled, not fitted: neither side short of the cell.
        #expect(cg.width >= 280 && cg.height >= 412, "\(cg.width)×\(cg.height)")
    }

    @Test("a cover turned by its EXIF orientation is sized as it is drawn")
    func rotatedCover() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mirrolit-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("cover.jpg")
        // Stored 4500×3000, orientation 6 (turned a quarter): drawn 3000×4500.
        let stored = try #require(UIImage(data: largeImage(width: 4500, height: 3000))?.cgImage)
        let destination = try #require(CGImageDestinationCreateWithURL(file as CFURL, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, stored, [kCGImagePropertyOrientation: 6] as CFDictionary)
        #expect(CGImageDestinationFinalize(destination))

        let cg = try #require(BookCover.decode(file.path, filling: CGSize(width: 280, height: 412))?.cgImage)

        #expect(cg.width >= 280 && cg.height >= 412, "\(cg.width)×\(cg.height)")
        #expect(cg.width <= 290 && cg.height <= 430, "\(cg.width)×\(cg.height)")
    }

    @Test("a missing or undecodable cover file gives nil")
    func undecodable() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mirrolit-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("cover.jpg")
        try Data("not an image".utf8).write(to: file)

        #expect(BookCover.decode(file.path, filling: CGSize(width: 280, height: 412)) == nil)
        #expect(BookCover.decode(dir.appendingPathComponent("none.jpg").path, filling: CGSize(width: 280, height: 412)) == nil)
    }

    @Test("a card reads title and author once; progress and the finished badge when shown")
    func accessibilityLabel() {
        let emma = BookItem(uri: "b1", title: "Emma", author: "Jane Austen", coverPath: nil, chapterCount: 10)
        #expect(BookCoverCard.accessibilityText(emma) == "Emma, by Jane Austen")

        var reading = emma
        reading.progress = 0.426
        reading.lastChapterIndex = 3
        #expect(BookCoverCard.accessibilityText(reading) == "Emma, by Jane Austen, 42%, chapter 4 of 10")

        var finished = emma
        finished.isFinished = true
        finished.progress = 1
        finished.lastChapterIndex = 9
        #expect(BookCoverCard.accessibilityText(finished) == "Emma, by Jane Austen, 100%, chapter 10 of 10, Finished")
    }

    /// A JPEG of `width`×`height` pixels.
    private func largeImage(width: Int, height: Int) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format)
        return renderer.jpegData(withCompressionQuality: 0.5) { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
    }
}

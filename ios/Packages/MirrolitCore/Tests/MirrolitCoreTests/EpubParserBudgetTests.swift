import Foundation
import Testing
@testable import MirrolitCore

/// The size budget must not refuse an ordinary illustrated catalog book. Gutenberg's Count of Monte
/// Cristo (.epub.images, what the Catalog downloads) is 82.4 MiB of entries, the largest 0.25 MiB;
/// counting every picture against memory/4 refused it on a 256 MiB heap, and Treasure Island (47.4 MiB)
/// under ~190 MiB — v25 opened both. Pictures are streamed to files, so only text counts against the
/// memory budget; the whole book still has the 300 MB zip-bomb bound.
@Suite struct EpubParserBudgetTests {
    private let heap: Int64 = 4 * 1024 * 1024 // memory budget memory/4 = 1 MiB

    private func epub(_ dir: URL, chapterBytes: Int, images: [Data]) throws -> URL {
        let f = EpubFixtures.bookFile(in: dir)
        let imgs = images.indices.map { #"<div><img src="p\#($0).png" alt="Plate \#($0)"/></div>"# }.joined()
        let filler = "<p>" + String(repeating: "word ", count: chapterBytes / 5) + "</p>"
        let manifest = #"<item id="c0" href="c0.xhtml" media-type="application/xhtml+xml"/>"# +
            images.indices.map { #"<item id="p\#($0)" href="p\#($0).png" media-type="image/png"/>"# }.joined()
        try writeZip(f, [EpubFixtures.container,
                         ZipEntrySpec("OEBPS/c0.xhtml", #"<?xml version="1.0" encoding="utf-8"?><html xmlns="http://www.w3.org/1999/xhtml"><head><title>t</title></head><body><h1>One</h1><p>Start.</p>\#(imgs)\#(filler)</body></html>"#)]
                     + images.enumerated().map { ZipEntrySpec("OEBPS/p\($0.offset).png", $0.element) }
                     + [EpubFixtures.opf(manifest: manifest, spine: #"<itemref idref="c0"/>"#)])
        return f
    }

    private func png(_ size: Int, seed: Int) -> Data { Data(EpubFixtures.png) + pseudoRandomBytes(size, seed: seed) }

    private func parse(_ file: URL, _ dir: URL) async throws -> Book {
        try await EpubParser().parse(EpubFixtures.source(file), in: EpubFixtures.environment(dir, memoryLimit: heap))
    }

    @Test("pictures that together exceed the memory budget still open, every picture saved")
    func picturesOverTheBudgetOpen() async throws {
        try await withTempDir { dir in
            let images = (0..<12).map { png(200 * 1024, seed: $0) } // 2.4 MiB of pictures > 1 MiB budget
            let book = try await parse(try epub(dir, chapterBytes: 10_000, images: images), dir)

            #expect(book.chapters.count == 1)
            let saved = book.chapters[0].images.map { URL(fileURLWithPath: $0.path) }
            #expect(saved.count == 12)
            for (i, f) in saved.enumerated() {
                #expect(try Data(contentsOf: f) == images[i], "picture \(i)")
            }
        }
    }

    @Test("text over the memory budget is still refused")
    func textOverTheBudgetIsRefused() async throws {
        try await withTempDir { dir in
            let file = try epub(dir, chapterBytes: 2 * 1024 * 1024, images: [])
            await #expect(throws: BookTooLargeException.self) { try await parse(file, dir) }
        }
    }
}

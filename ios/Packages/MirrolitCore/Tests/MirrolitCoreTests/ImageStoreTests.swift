import Foundation
import Testing
@testable import MirrolitCore
import MirrolitCoreTestSupport

/// `ImageStore`: one case per `sniffExtension` branch (Kotlin has jpg / png / gif / webp and a jpg
/// fallback -- no BMP or SVG branch), the final file name, and `stage` with and without `move`.
@Suite struct ImageStoreTests {
    private let fm = FileManager.default

    private func data(_ bytes: [UInt8]) -> Data { Data(bytes) }

    @Test("JPEG magic (FF D8, at least 3 bytes) is jpg")
    func jpeg() {
        #expect(ImageStore.sniffExtension(data([0xFF, 0xD8, 0xFF])) == "jpg")
    }

    @Test("PNG magic (89 'P', at least 4 bytes) is png; 3 bytes are not enough")
    func png() {
        #expect(ImageStore.sniffExtension(data([0x89, 0x50, 0x4E, 0x47])) == "png")
        #expect(ImageStore.sniffExtension(data([0x89, 0x50, 0x4E])) == "jpg")
    }

    @Test("GIF magic ('G' 'I', at least 3 bytes) is gif; 2 bytes are not enough")
    func gif() {
        #expect(ImageStore.sniffExtension(Data("GIF".utf8)) == "gif")
        #expect(ImageStore.sniffExtension(Data("GI".utf8)) == "jpg")
    }

    @Test("WebP magic ('R' 'I' .. 'W' 'E' at 8, at least 12 bytes) is webp; RIFF of another kind is not")
    func webp() {
        #expect(ImageStore.sniffExtension(Data("RIFF\0\0\0\0WEBP".utf8)) == "webp")
        #expect(ImageStore.sniffExtension(Data("RIFF\0\0\0\0WEB".utf8)) == "jpg")
        #expect(ImageStore.sniffExtension(Data("RIFF\0\0\0\0WEXX".utf8)) == "webp") // only 'W' 'E' are looked at
        #expect(ImageStore.sniffExtension(Data("RIFF\0\0\0\0WAVE".utf8)) == "jpg")
        #expect(ImageStore.sniffExtension(Data("RIFF\0\0\0\0XEBP".utf8)) == "jpg")
    }

    @Test("anything else, empty included, falls back to jpg")
    func fallback() {
        #expect(ImageStore.sniffExtension(Data("<svg xmlns".utf8)) == "jpg")
        #expect(ImageStore.sniffExtension(data([0x42, 0x4D, 0, 0])) == "jpg") // BMP: no branch in Kotlin
        #expect(ImageStore.sniffExtension(Data()) == "jpg")
    }

    @Test("a slice of Data is sniffed from its own start")
    func slice() {
        let bytes = data([0, 0x89, 0x50, 0x4E, 0x47])
        #expect(ImageStore.sniffExtension(bytes[1...]) == "png")
    }

    @Test("targetFile: images/<sanitized name>.<sniffed ext>, one _ per code point, cut at 100, img when empty")
    func targetFile() throws {
        try withTempDir { (tmp: URL) throws in
            let png = data([0x89, 0x50, 0x4E, 0x47])
            let images = tmp.appendingPathComponent("images", isDirectory: true)
            let names = PictureNames()
            #expect(ImageStore.targetFile(filesDir: tmp, bytes: png, baseName: "ab12_c 𠀋é/..", names: names, source: "1").path
                == images.appendingPathComponent("ab12_c____...png").path)
            #expect(fm.fileExists(atPath: images.path))
            #expect(ImageStore.targetFile(filesDir: tmp, bytes: png, baseName: String(repeating: "x", count: 150), names: names, source: "2").lastPathComponent
                == String(repeating: "x", count: 100) + ".png")
            #expect(ImageStore.targetFile(filesDir: tmp, bytes: png, baseName: "ab12_c____..", names: names, source: "4").lastPathComponent
                == "ab12_c____.._\(stableId("4")).png", "another picture's name")
            #expect(ImageStore.targetFile(filesDir: tmp, bytes: Data(), baseName: "", names: names, source: "3").lastPathComponent == "img.jpg")
        }
    }

    @Test("header reads the first 12 bytes, fewer when the file is shorter")
    func header() throws {
        try withTempDir { (tmp: URL) throws in
            let long = tmp.appendingPathComponent("long")
            try Data((0..<40).map { UInt8($0) }).write(to: long)
            #expect(try ImageStore.header(long) == Data((0..<12).map { UInt8($0) }))
            let short = tmp.appendingPathComponent("short")
            try Data([1, 2]).write(to: short)
            #expect(try ImageStore.header(short) == Data([1, 2]))
            #expect(throws: (any Error).self) { try ImageStore.header(tmp.appendingPathComponent("missing")) }
        }
    }

    private func source(_ tmp: URL, _ bytes: Data) throws -> URL {
        let url = tmp.appendingPathComponent("e0")
        try bytes.write(to: url)
        return url
    }

    @Test("stage with move: the source is renamed into the temp, the final file appears only on commit")
    func stageWithMove() throws {
        try withTempDir { (tmp: URL) throws in
            let png = data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3])
            let src = try source(tmp, png)
            let staged = StagedFiles()

            let path = ImageStore.stage(filesDir: tmp, source: src, baseName: "book_p 1", staged: staged, names: PictureNames(), sourceName: "e0", move: true)

            let final = tmp.appendingPathComponent("images/book_p_1.png")
            #expect(path == final.path)
            #expect(!fm.fileExists(atPath: src.path))
            #expect(!fm.fileExists(atPath: final.path))
            #expect(staged.commit() == [])
            #expect(try Data(contentsOf: final) == png)
            #expect(try fm.contentsOfDirectory(atPath: final.deletingLastPathComponent().path) == ["book_p_1.png"])
        }
    }

    @Test("stage without move: the source is copied and stays")
    func stageWithoutMove() throws {
        try withTempDir { (tmp: URL) throws in
            let gif = Data("GIF89a".utf8)
            let src = try source(tmp, gif)
            let staged = StagedFiles()

            let path = ImageStore.stage(filesDir: tmp, source: src, baseName: "cover", staged: staged, names: PictureNames(), sourceName: "e0", move: false)

            #expect(path == tmp.appendingPathComponent("images/cover.gif").path)
            #expect(try Data(contentsOf: src) == gif)
            _ = staged.commit()
            #expect(try Data(contentsOf: URL(fileURLWithPath: path!)) == gif)
        }
    }

    @Test("stage of an empty or missing source gives no path and loses nothing")
    func stageEmptySource() throws {
        try withTempDir { (tmp: URL) throws in
            let staged = StagedFiles()
            #expect(ImageStore.stage(filesDir: tmp, source: try source(tmp, Data()), baseName: "a", staged: staged, names: PictureNames(), sourceName: "e0", move: true) == nil)
            #expect(ImageStore.stage(filesDir: tmp, source: tmp.appendingPathComponent("gone"), baseName: "a", staged: staged, names: PictureNames(), sourceName: "e0", move: false) == nil)
            let crashes = FakeCrashReporter()
            staged.reportLost(crashes, book: "an EPUB")
            #expect(crashes.calls.isEmpty)
        }
    }

    @Test("stage whose copy fails keeps the path of an owned file that holds the same picture, and notes the loss", arguments: [true, false])
    func stageFailedCopyKeepsOwnedFile(isSame: Bool) throws {
        try withTempDir { (tmp: URL) throws in
            let images = tmp.appendingPathComponent("images", isDirectory: true)
            try fm.createDirectory(at: images, withIntermediateDirectories: true)
            let owned = images.appendingPathComponent("a.jpg")
            let picture = data([0xFF, 0xD8, 0xFF])
            let old = isSame ? picture : Data("old".utf8)
            try old.write(to: owned)
            let src = try source(tmp, picture)
            // The temp name is taken by a directory: neither rename nor copy can create it.
            try fm.createDirectory(at: images.appendingPathComponent("blocked/x", isDirectory: true), withIntermediateDirectories: true)
            let staged = StagedFiles(tempNameFor: { _ in "blocked" })

            #expect(ImageStore.stage(filesDir: tmp, source: src, baseName: "a", staged: staged, names: PictureNames(), sourceName: "e0", move: false) == (isSame ? owned.path : nil))
            let crashes = FakeCrashReporter()
            staged.reportLost(crashes, book: "an EPUB")
            #expect(crashes.calls.map(\.message) == ["1 picture of an EPUB book could not be saved"])
            #expect(try Data(contentsOf: owned) == old)
        }
    }
}

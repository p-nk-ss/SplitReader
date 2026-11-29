import Foundation
@testable import MirrolitCore
import ZIPFoundation

/// One entry of a test zip: deflated unless `stored` (EPUB's leading `mimetype` is stored).
struct ZipEntrySpec {
    var name: String
    var data: Data
    var stored = false

    init(_ name: String, _ data: Data, stored: Bool = false) {
        self.name = name
        self.data = data
        self.stored = stored
    }

    init(_ name: String, _ text: String, stored: Bool = false) {
        self.init(name, Data(text.utf8), stored: stored)
    }
}

/// Writes `entries` in order as a zip at `url` (what the Kotlin tests do with `ZipOutputStream`).
func writeZip(_ url: URL, _ entries: [ZipEntrySpec]) throws {
    let archive = try Archive(url: url, accessMode: .create)
    for e in entries {
        try archive.addEntry(
            with: e.name, type: .file, uncompressedSize: Int64(e.data.count),
            compressionMethod: e.stored ? .none : .deflate
        ) { position, size in
            e.data.subdata(in: Int(position)..<Int(position) + size)
        }
    }
}

/// The scaffolding the Kotlin EPUB tests share: the `container.xml` pointing at `OEBPS/content.opf`,
/// a stored `mimetype`, and an OPF with a given manifest and spine.
enum EpubFixtures {
    static let mimetype = ZipEntrySpec("mimetype", "application/epub+zip", stored: true)

    static let container = ZipEntrySpec(
        "META-INF/container.xml",
        """
        <?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>
        """
    )

    static func opf(manifest: String, spine: String) -> ZipEntrySpec {
        ZipEntrySpec(
            "OEBPS/content.opf",
            """
            <?xml version="1.0" encoding="utf-8"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="id">x</dc:identifier><dc:title>T</dc:title><dc:language>en</dc:language></metadata><manifest>\(manifest)</manifest><spine>\(spine)</spine></package>
            """
        )
    }

    static let png: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    /// A fresh `b<n>.epub` path in `dir` (Kotlin: `File(tmp.root, "b${System.nanoTime()}.epub")`).
    static func bookFile(in dir: URL) -> URL {
        dir.appendingPathComponent("b\(DispatchTime.now().uptimeNanoseconds).epub")
    }

    /// The Robolectric context's dirs, as directories under `dir`.
    static func environment(_ dir: URL, memoryLimit: Int64? = nil, now: (@Sendable () -> Date)? = nil) throws -> ParserEnvironment {
        let files = dir.appendingPathComponent("files", isDirectory: true)
        let cache = dir.appendingPathComponent("cache", isDirectory: true)
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        var env = ParserEnvironment(filesDir: files, cacheDir: cache)
        if let memoryLimit { env.memoryLimit = memoryLimit }
        if let now { env.now = now }
        return env
    }

    /// Kotlin `Uri.fromFile(f)`: the book's key is the file URL string.
    static func source(_ file: URL) -> BookSource {
        BookSource(file: file, fileName: file.lastPathComponent, key: file.absoluteString)
    }
}

/// Kotlin `kotlin.random.Random(seed).nextBytes(n)` is not reproduced (the bytes only need to be
/// incompressible and distinct per seed): a SplitMix64 stream.
func pseudoRandomBytes(_ count: Int, seed: Int) -> Data {
    var state = UInt64(bitPattern: Int64(seed)) &+ 0x9E37_79B9_7F4A_7C15
    var out = Data(capacity: count)
    while out.count < count {
        state = state &+ 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        withUnsafeBytes(of: z.littleEndian) { out.append(contentsOf: $0.prefix(count - out.count)) }
    }
    return out
}

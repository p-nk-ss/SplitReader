import Foundation
@testable import MirrolitCore

/// Kotlin's `TestEpub`: a small EPUB for a parser test, any archive entries, any manifest and spine text.
enum TestEpub {
    static func html(_ body: String) -> String {
        #"<?xml version="1.0" encoding="utf-8"?><html xmlns="http://www.w3.org/1999/xhtml"><head><title>t</title></head><body>\#(body)</body></html>"#
    }

    /// Bytes the parser takes for a PNG; `content(_:)` tells one picture from another.
    static func picture(_ content: String) -> Data { Data(EpubFixtures.png) + Data(content.utf8) }

    /// What `picture` was made of, read back from the file the parser saved.
    static func content(_ path: String) throws -> String {
        String(decoding: try Data(contentsOf: URL(fileURLWithPath: path)).dropFirst(EpubFixtures.png.count), as: UTF8.self)
    }

    static func doc(_ id: String, _ href: String, _ attributes: String = "") -> String {
        #"<item id="\#(id)" href="\#(href)" media-type="application/xhtml+xml" \#(attributes)/>"#
    }

    static func write(
        _ dir: URL,
        _ entries: [(String, Data)],
        manifest: String,
        spine: [String],
        opfPath: String = "OEBPS/content.opf",
        metadata: String = ""
    ) throws -> URL {
        let f = EpubFixtures.bookFile(in: dir)
        var all = [ZipEntrySpec("mimetype", "application/epub+zip")]
        if !entries.contains(where: { $0.0 == "META-INF/container.xml" }) {
            all.append(ZipEntrySpec("META-INF/container.xml", #"<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="\#(opfPath)" media-type="application/oebps-package+xml"/></rootfiles></container>"#))
        }
        let refs = spine.map { #"<itemref idref="\#($0)"/>"# }.joined()
        all.append(ZipEntrySpec(opfPath, #"<?xml version="1.0" encoding="utf-8"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="id">x</dc:identifier><dc:title>T</dc:title><dc:language>en</dc:language>\#(metadata)</metadata><manifest>\#(manifest)</manifest><spine>\#(refs)</spine></package>"#))
        try writeZip(f, all + entries.map { ZipEntrySpec($0.0, $0.1) })
        return f
    }
}

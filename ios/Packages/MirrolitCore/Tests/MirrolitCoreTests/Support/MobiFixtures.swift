import Foundation
@testable import MirrolitCore

/// Builds classic MOBI 6 files for the Swift-only MobiParser tests: PDB header, record-info table,
/// record 0 (PalmDOC header + a 0xE8-byte MOBI header + EXTH + full name), text records, image
/// records. Each field can be set to a hostile value; `declaredHeaderLength` is what the header says
/// its length is (the bytes written are always 0xE8, so the EXTH of a hostile length is not where
/// the header points).
struct MobiBuilder {
    static let headerBytes = 0xE8

    var compression = 1
    var encryption = 0
    var textEncoding = 65001
    var fileVersion = 6
    var declaredHeaderLength = MobiBuilder.headerBytes
    var exthPresent = true
    var exth: [(type: Int, data: [UInt8])] = []
    /// The EXTH record count field; nil = `exth.count`.
    var exthCount: Int?
    /// A raw EXTH record length to write instead of the true one, by record index.
    var exthLengthOverride: [Int: Int] = [:]
    var fullName: [UInt8] = []
    /// (offset, length) written at 0x54 / 0x58 instead of the full name's own.
    var fullNameField: (Int, Int)?
    var extraDataFlags = 0
    /// nil = the first record after the text records.
    var firstImageIndex: Int?
    var rec0Padding = 0
    var text: [[UInt8]] = [Array("<h1>One</h1><p>Hello there, a paragraph with enough words.</p>".utf8)]
    var images: [[UInt8]] = []
    /// Record-info data offsets to write instead of the true ones, by record index.
    var offsetOverride: [Int: Int] = [:]
    var pdbName: [UInt8] = Array("Builder Test".utf8)

    static func u16(_ v: Int) -> [UInt8] { [UInt8(truncatingIfNeeded: v >> 8), UInt8(truncatingIfNeeded: v)] }
    static func u32(_ v: Int) -> [UInt8] {
        [UInt8(truncatingIfNeeded: v >> 24), UInt8(truncatingIfNeeded: v >> 16), UInt8(truncatingIfNeeded: v >> 8), UInt8(truncatingIfNeeded: v)]
    }

    func build() -> Data {
        let u16 = Self.u16, u32 = Self.u32
        var rec0: [UInt8] = []
        // PalmDOC header: compression, unused, text length, text record count, record size, encryption, unused
        rec0 += u16(compression) + u16(0) + u32(0) + u16(text.count) + u16(4096) + u16(encryption) + u16(0)
        var mobi = [UInt8](repeating: 0, count: Self.headerBytes)
        func put(_ bytes: [UInt8], _ rec0Offset: Int) {
            let at = rec0Offset - 16
            mobi.replaceSubrange(at..<(at + bytes.count), with: bytes)
        }
        put(Array("MOBI".utf8), 16)
        put(u32(declaredHeaderLength), 20)
        put(u32(textEncoding), 28)
        put(u32(fileVersion), 36)
        put(u32(firstImageIndex ?? (1 + text.count)), 108)
        put(u32(exthPresent ? 0x40 : 0), 0x80)
        put(u16(extraDataFlags), 0xF2)
        var exthBytes: [UInt8] = []
        if exthPresent {
            var body: [UInt8] = []
            for (i, r) in exth.enumerated() { body += u32(r.type) + u32(exthLengthOverride[i] ?? (8 + r.data.count)) + r.data }
            exthBytes = Array("EXTH".utf8) + u32(12 + body.count) + u32(exthCount ?? exth.count) + body
        }
        let nameOffset = 16 + Self.headerBytes + exthBytes.count
        let (nameOff, nameLen) = fullNameField ?? (fullName.isEmpty ? (0, 0) : (nameOffset, fullName.count))
        put(u32(nameOff), 0x54)
        put(u32(nameLen), 0x58)
        rec0 += mobi + exthBytes + fullName + [UInt8](repeating: 0, count: rec0Padding)

        let records: [[UInt8]] = [rec0] + text + images
        var header = [UInt8](repeating: 0, count: 78)
        header.replaceSubrange(0..<min(31, pdbName.count), with: pdbName.prefix(31))
        header.replaceSubrange(60..<68, with: Array("BOOKMOBI".utf8))
        header.replaceSubrange(76..<78, with: u16(records.count))
        var out = header
        var offset = 78 + records.count * 8 + 2
        for (i, r) in records.enumerated() { out += u32(offsetOverride[i] ?? offset) + u32(i); offset += r.count }
        out += u16(0)
        for r in records { out += r }
        return Data(out)
    }
}

/// PalmDOC-compresses ASCII text the simple way a MOBI writer may: a space before 0x40...0x7F is one
/// byte (`0x80 ^ c`), a repeat of 3...10 bytes from up to 2047 back is a pair, anything else literal.
func palmDocCompress(_ text: [UInt8]) -> [UInt8] {
    var out: [UInt8] = []
    var i = 0
    while i < text.count {
        var bestLen = 0, bestDist = 0
        if i >= 1 {
            for dist in 1...min(i, 2047) {
                var len = 0
                while len < 10 && i + len < text.count && text[i + len - dist] == text[i + len] { len += 1 }
                if len > bestLen { bestLen = len; bestDist = dist }
            }
        }
        if bestLen >= 3 {
            let pair = 0x8000 | (bestDist << 3) | (bestLen - 3)
            out += [UInt8(pair >> 8), UInt8(pair & 0xFF)]
            i += bestLen
        } else if text[i] == 0x20, i + 1 < text.count, (0x40...0x7F).contains(text[i + 1]) {
            out.append(text[i + 1] ^ 0x80)
            i += 2
        } else if (0x01...0x08).contains(text[i]) || text[i] >= 0x80 {
            out += [0x01, text[i]] // a run of one literal byte
            i += 1
        } else {
            out.append(text[i])
            i += 1
        }
    }
    return out
}

/// Hostile and edge-case headers, each checked against the Kotlin code in jshell (task-6 report,
/// "Edge cases"); `MobiParserTests` pins what Android does with each.
enum MobiEdgeCases {
    static let jpeg: [UInt8] = [0xFF, 0xD8, 0xFF] + Array("cover".utf8)

    static var all: [(name: String, bytes: Data)] {
        var cases: [(String, Data)] = []
        func add(_ name: String, _ change: (inout MobiBuilder) -> Void) {
            var b = MobiBuilder()
            change(&b)
            cases.append((name, b.build()))
        }
        let u32 = MobiBuilder.u32
        add("plain") { _ in }
        add("cover") { b in b.exth = [(201, u32(0))]; b.images = [jpeg] }
        add("cover png") { b in b.exth = [(201, u32(1))]; b.images = [jpeg, [0x89, 0x50, 0x4E, 0x47]] }
        add("cover gif") { b in b.exth = [(201, u32(1))]; b.images = [jpeg, Array("GIF89a".utf8)] }
        add("cover unknown is jpg") { b in b.exth = [(201, u32(0))]; b.images = [Array("RIFFxxxxWEBP".utf8)] }
        add("cover record past the end") { b in b.exth = [(201, u32(0))]; b.images = [jpeg]; b.offsetOverride = [2: 0x7FFF_FFF0] }
        add("cover offset negative") { b in b.exth = [(201, u32(-1))]; b.images = [jpeg] }
        add("cover offset wraps") { b in b.exth = [(201, u32(0x7FFF_FFFF))]; b.images = [jpeg] }
        add("empty cover record") { b in b.exth = [(201, u32(0))]; b.images = [[]] }
        add("exth start wraps negative") { b in b.declaredHeaderLength = 0x7FFF_FFF8 }
        add("exth start negative") { b in b.declaredHeaderLength = -100 }
        add("exth length wraps") { b in b.exth = [(100, Array("A".utf8))]; b.exthLengthOverride = [0: 0x7FFF_FFF0] }
        add("exth length short") { b in b.exth = [(100, Array("A".utf8)), (503, Array("T".utf8))]; b.exthLengthOverride = [0: 4] }
        add("exth count huge") { b in b.exth = [(503, Array("Title".utf8))]; b.exthCount = 0x7FFF_FFFF; b.rec0Padding = 64 }
        add("exth count negative") { b in b.exth = [(503, Array("Title".utf8))]; b.exthCount = -1 }
        add("exth texts cp1252 and trimmed") { b in
            b.exth = [
                (503, [0xA0, 0x20] + Array("Caf".utf8) + [0xE9, 0x81, 0x80, 0x20, 0x0B]),
                (100, Array(" Au\u{0}thor ".utf8)),
                (103, Array("<b>About</b> it, a description long enough to be the synopsis of the book.".utf8)),
            ]
        }
        add("exth 201 long data") { b in b.exth = [(201, [0x01, 0x00, 0x00, 0x00, 0x00])]; b.images = [jpeg] }
        add("exth flag off") { b in b.exth = [(503, Array("Title".utf8))]; b.exthPresent = false }
        add("full name") { b in b.fullName = Array("  Nom \u{E9}t\u{1F600} ".utf8) }
        add("full name cp1252") { b in b.textEncoding = 1252; b.fullName = [0x93, 0x41, 0x94, 0x9D] }
        add("full name blank") { b in b.fullName = Array(" \u{A0} ".utf8) }
        add("full name wraps") { b in b.fullNameField = (0x7FFF_FFF0, 0x20) }
        add("full name past the end") { b in b.fullNameField = (10, 100_000) }
        add("pdb name with high bytes") { b in b.pdbName = [0x20, 0x41, 0xC3, 0xA9, 0x42, 0x20] }
        add("pdb name blank") { b in b.pdbName = [0x20, 0x09] }
        add("cp1252 text") { b in
            b.textEncoding = 1252
            b.text = [Array("<p>Caf".utf8) + [0xE9, 0x20, 0x80, 0x81, 0x8D, 0x8F, 0x90, 0x9D, 0x9F] + Array(" text here.</p>".utf8)]
        }
        add("unknown code page is cp1252") { b in b.textEncoding = 1251; b.text = [Array("<p>".utf8) + [0xC0, 0xE9] + Array("</p>".utf8)] }
        add("invalid utf8") { b in
            b.text = [Array("<p>a".utf8) + [0xED, 0xA0, 0x80, 0x41, 0xC0, 0xAF, 0xF4, 0x90, 0x80, 0x80, 0xE2, 0x82] + Array("b</p>".utf8)]
        }
        add("palmdoc with trailing entries") { b in
            b.compression = 2
            b.extraDataFlags = 0b11
            let html = Array("<h1>Title</h1><p>Hello hello hello world, Hello hello again.</p>".utf8)
            b.text = [palmDocCompress(html) + [0x00] + [0x41, 0x42, 0x83]]
        }
        add("palmdoc two records") { b in
            b.compression = 2
            b.text = [palmDocCompress(Array("<p>First record text, ".utf8)), palmDocCompress(Array("continued in the second.</p>".utf8))]
        }
        add("version 8") { b in b.fileVersion = 8 }
        add("version negative") { b in b.fileVersion = -1 }
        add("drm") { b in b.encryption = 2 }
        add("huff") { b in b.compression = 17480 }
        add("no text") { b in b.text = [Array("<p> \u{A0} </p>".utf8)] }
        add("text record past the end") { b in b.offsetOverride = [1: 0x7FFF_FFF0] }
        add("record 0 negative offset") { b in b.offsetOverride = [0: -5] }
        add("record 0 reversed") { b in b.offsetOverride = [0: 500] }
        return cases
    }
}

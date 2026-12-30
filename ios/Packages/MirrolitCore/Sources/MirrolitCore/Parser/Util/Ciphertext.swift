import Foundation

/// How much of a file is looked at.
private let SAMPLE = 4096

/// Whether `document`, which `encryption.xml` lists as encrypted, really is: a book whose protection was
/// removed may still carry the list, and must open. Told by its control bytes (0x01-0x1F but for tab,
/// line ends, form feed and ISO-2022's escape): one byte in ten of any ciphertext, none of a page in
/// any encoding. Ciphertext is more than 1 in 20 of them, or has some and not one tag.
///
/// What a page begins with does not matter, so a BOM, blanks or comments may stand first and `<` may be
/// ciphertext. UTF-16 is told first, by a tag: the high bytes of its letters look like control bytes.
func looksEncrypted(_ document: Data) -> Bool {
    let bytes = [UInt8](document.prefix(SAMPLE))
    let n = bytes.count
    func at(_ i: Int) -> UInt8? { i < n ? bytes[i] : nil }
    func startsTag(_ c: UInt8?) -> Bool {
        guard let c else { return false }
        return c == UInt8(ascii: "!") || c == UInt8(ascii: "?") || c == UInt8(ascii: "/") ||
            (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(c) || (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(c)
    }
    var tag = false
    var controls = 0
    for i in 0..<n {
        let c = bytes[i]
        if c == UInt8(ascii: "<") {
            // `<` 0 `p` 0, or 0 `<` 0 `p`
            if at(i + 1) == 0 && startsTag(at(i + 2)) && (at(i + 3) == 0 || (i > 0 && bytes[i - 1] == 0)) { return false }
            if startsTag(at(i + 1)) { tag = true }
        } else if (0x01...0x1F).contains(c) && c != 0x09 && c != 0x0A && c != 0x0C && c != 0x0D && c != 0x1B {
            controls += 1
        }
    }
    return controls * 20 > n || (controls > 0 && !tag)
}

package com.example.splitreader.domain.parser.util

/** How much of a file is looked at. */
private const val SAMPLE = 4096

/**
 * Whether [document], which `encryption.xml` lists as encrypted, really is: a book whose protection was
 * removed may still carry the list, and must open. Told by its control bytes (0x01-0x1F but for tab,
 * line ends, form feed and ISO-2022's escape): one byte in ten of any ciphertext, none of a page in
 * any encoding. Ciphertext is more than 1 in 20 of them, or has some and not one tag.
 *
 * What a page begins with does not matter, so a BOM, blanks or comments may stand first and `<` may be
 * ciphertext. UTF-16 is told first, by a tag: the high bytes of its letters look like control bytes.
 */
internal fun looksEncrypted(document: ByteArray): Boolean {
    val n = minOf(document.size, SAMPLE)
    fun at(i: Int) = if (i < n) document[i].toInt() and 0xFF else -1
    fun startsTag(c: Int) = c == '!'.code || c == '?'.code || c == '/'.code || c in 'A'.code..'Z'.code || c in 'a'.code..'z'.code
    var tag = false
    var controls = 0
    for (i in 0 until n) {
        val c = at(i)
        if (c == '<'.code) {
            // `<` 0 `p` 0, or 0 `<` 0 `p`
            if (at(i + 1) == 0 && startsTag(at(i + 2)) && (at(i + 3) == 0 || (i > 0 && at(i - 1) == 0))) return false
            if (startsTag(at(i + 1))) tag = true
        } else if (c in 0x01..0x1F && c != 0x09 && c != 0x0A && c != 0x0C && c != 0x0D && c != 0x1B) {
            controls++
        }
    }
    return controls * 20 > n || (controls > 0 && !tag)
}

package com.example.splitreader.domain.parser

import android.net.Uri
import java.io.File
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

/** A small EPUB for a parser test: any archive entries, any manifest and spine text. */
internal object TestEpub {
    private val PNG = byteArrayOf(0x89.toByte(), 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A)

    fun html(body: String) =
        """<?xml version="1.0" encoding="utf-8"?><html xmlns="http://www.w3.org/1999/xhtml"><head><title>t</title></head><body>$body</body></html>"""

    /** Bytes the parser takes for a PNG; [content] tells one picture from another (see [content]). */
    fun picture(content: String): ByteArray = PNG + content.toByteArray()

    /** What [picture] was made of, read back from the file the parser saved. */
    fun content(path: String): String = File(path).readBytes().drop(PNG.size).toByteArray().toString(Charsets.UTF_8)

    fun doc(id: String, href: String, attributes: String = "") =
        """<item id="$id" href="$href" media-type="application/xhtml+xml" $attributes/>"""

    fun write(
        dir: File,
        entries: List<Pair<String, ByteArray>>,
        manifest: String,
        spine: List<String>,
        opfPath: String = "OEBPS/content.opf",
        metadata: String = "",
    ): Uri {
        val f = File(dir, "b${System.nanoTime()}.epub")
        ZipOutputStream(f.outputStream()).use { z ->
            fun put(name: String, bytes: ByteArray) { z.putNextEntry(ZipEntry(name)); z.write(bytes); z.closeEntry() }
            put("mimetype", "application/epub+zip".toByteArray())
            if (entries.none { it.first == "META-INF/container.xml" }) put("META-INF/container.xml", """<?xml version="1.0"?><container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="$opfPath" media-type="application/oebps-package+xml"/></rootfiles></container>""".toByteArray())
            put(opfPath, """<?xml version="1.0" encoding="utf-8"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="id"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="id">x</dc:identifier><dc:title>T</dc:title><dc:language>en</dc:language>$metadata</metadata><manifest>$manifest</manifest><spine>${spine.joinToString("") { """<itemref idref="$it"/>""" }}</spine></package>""".toByteArray())
            entries.forEach { (name, bytes) -> put(name, bytes) }
        }
        return Uri.fromFile(f)
    }
}

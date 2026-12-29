package com.example.splitreader.domain.parser

import android.app.Application
import androidx.test.core.app.ApplicationProvider
import com.example.splitreader.domain.model.ParseResult
import com.example.splitreader.domain.parser.TestEpub.doc
import com.example.splitreader.domain.parser.TestEpub.html
import com.example.splitreader.domain.parser.TestEpub.picture
import com.example.splitreader.domain.usecase.ParseBookUseCase
import com.example.splitreader.fakes.FakeCrashReporter
import kotlinx.coroutines.flow.last
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.io.File
import kotlin.random.Random

/**
 * An EPUB whose text is encrypted says so, as a protected MOBI does, instead of opening as an empty
 * book. `META-INF/encryption.xml` alone proves nothing: it also lists obfuscated fonts.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class EpubParserProtectedTest {
    @get:Rule val tmp = TemporaryFolder()

    private val context: Application get() = ApplicationProvider.getApplicationContext()

    private val refused = "refused: This EPUB is DRM-protected and can't be opened."
    private val opened = "opened: [One, Two]"
    private val aes = "http://www.w3.org/2001/04/xmlenc#aes128-cbc"

    private fun encrypted(uri: String, algorithm: String? = aes, keyInfo: String = "") =
        """<enc:EncryptedData>${algorithm?.let { """<enc:EncryptionMethod Algorithm="$it"/>""" }.orEmpty()}$keyInfo<enc:CipherData><enc:CipherReference URI="$uri"/></enc:CipherData></enc:EncryptedData>"""

    private fun encryption(vararg data: String) =
        """<?xml version="1.0"?><encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container" xmlns:enc="http://www.w3.org/2001/04/xmlenc#">${data.joinToString("")}</encryption>""".toByteArray()

    private val one = html("""<h1>One</h1><p>Text.</p><div><img src="p.png" alt="a picture"/></div>""").toByteArray()
    private val two = html("<h1>Two</h1><p>Text.</p>").toByteArray()
    private val noise = Random(7).nextBytes(20_000)

    /** What the user gets from a book of two chapters, readable unless told otherwise, with this encryption.xml. */
    private suspend fun outcome(
        encryptionXml: ByteArray?,
        first: ByteArray = one,
        second: ByteArray = two,
        xmlName: String = "META-INF/encryption.xml",
    ): String {
        val uri = TestEpub.write(
            tmp.root,
            listOf(
                "OEBPS/nav.xhtml" to noise,
                "OEBPS/c1.xhtml" to first,
                "OEBPS/Text/ch 2.xhtml" to second,
                "OEBPS/p.png" to picture("P"),
                "OEBPS/f.otf" to Random(1).nextBytes(100),
            ) + listOfNotNull(encryptionXml?.let { xmlName to it }),
            manifest = doc("nav", "nav.xhtml", "properties=\"nav\"") + doc("c1", "c1.xhtml") + doc("c2", "Text/ch%202.xhtml") +
                """<item id="cover" href="p.png" media-type="image/png"/><item id="f" href="f.otf" media-type="font/otf"/>""",
            spine = listOf("nav", "c1", "c2"),
        )
        val parsers = setOf<BookParser>(EpubParser())
        return when (val r = ParseBookUseCase(parsers, context, FakeCrashReporter())(uri).last()) {
            is ParseResult.Success -> "opened: ${r.book.chapters.map { it.title }}"
            is ParseResult.Error -> "refused: ${r.message}"
            else -> "$r"
        }
    }

    @Test
    fun `an encrypted chapter refuses the book and leaves no file`() = runTest {
        assertEquals(refused, outcome(encryption(encrypted("OEBPS/c1.xhtml"), encrypted("OEBPS/Text/ch 2.xhtml")), noise, noise))
        val left = listOf(File(context.filesDir, "covers"), File(context.filesDir, "images"), context.cacheDir)
            .flatMap { it.list().orEmpty().toList() }
        assertEquals(emptyList<String>(), left)
    }

    @Test
    fun `one encrypted chapter is enough, its name percent-encoded or not`() = runTest {
        assertEquals(refused, outcome(encryption(encrypted("OEBPS/Text/ch 2.xhtml")), second = noise))
        assertEquals(refused, outcome(encryption(encrypted("OEBPS/Text/ch%202.xhtml")), second = noise))
        assertEquals(refused, outcome(encryption(encrypted("OEBPS/Text/ch+2.xhtml")), second = noise))
    }

    @Test
    fun `ciphertext that begins like markup is refused`() = runTest {
        assertEquals(refused, outcome(encryption(encrypted("OEBPS/c1.xhtml")), first = "<".toByteArray() + noise))
    }

    @Test
    fun `a book whose protection was removed opens though its list stayed`() = runTest {
        val list = encryption(encrypted("OEBPS/c1.xhtml"), encrypted("OEBPS/Text/ch 2.xhtml"))
        assertEquals(opened, outcome(list))
        val bom = byteArrayOf(0xEF.toByte(), 0xBB.toByte(), 0xBF.toByte())
        assertEquals(opened, outcome(list, first = bom + one, second = "\n <!-- note -->\n".toByteArray() + two))
        assertEquals(opened, outcome(list, second = byteArrayOf(0xFF.toByte(), 0xFE.toByte()) + String(two).toByteArray(Charsets.UTF_16LE)))
    }

    @Test
    fun `one listed chapter that cannot be read refuses the book though another can`() = runTest {
        val list = encryption(encrypted("OEBPS/c1.xhtml"), encrypted("OEBPS/Text/ch 2.xhtml"))
        assertEquals(refused, outcome(list, second = noise))
    }

    @Test
    fun `an unreadable chapter that is not listed does not count`() = runTest {
        assertEquals("opened: [One]", outcome(encryption(encrypted("OEBPS/c1.xhtml")), second = noise))
    }

    @Test
    fun `an entry without a method or with another prefix counts`() = runTest {
        assertEquals(refused, outcome(encryption(encrypted("OEBPS/c1.xhtml", algorithm = null)), noise))
        assertEquals(refused, outcome(encryption(encrypted("OEBPS/c1.xhtml")).toString(Charsets.UTF_8).replace("enc:", "").toByteArray(), noise))
        assertEquals(refused, outcome(encryption(encrypted("OEBPS/c1.xhtml")), noise, xmlName = "meta-inf/Encryption.xml"))
    }

    @Test
    fun `obfuscated fonts, encrypted pictures and the navigation document do not count`() = runTest {
        val fonts = listOf("http://www.idpf.org/2008/embedding", "http://ns.adobe.com/pdf/enc#RC").map { encrypted("OEBPS/f.otf", it) }
        assertEquals(opened, outcome(encryption(*fonts.toTypedArray())))
        assertEquals(opened, outcome(encryption(encrypted("OEBPS/f.otf"), encrypted("OEBPS/p.png"), encrypted("OEBPS/nav.xhtml"), encrypted("OEBPS/gone.xhtml"))))
    }

    @Test
    fun `font obfuscation named for a chapter is not protection`() = runTest {
        assertEquals("opened: [Two]", outcome(encryption(encrypted("OEBPS/c1.xhtml", "http://www.idpf.org/2008/embedding")), noise))
        assertEquals("opened: [Two]", outcome(encryption(encrypted("OEBPS/c1.xhtml", "http://ns.adobe.com/pdf/enc#RC")), noise))
    }

    @Test
    fun `the method that counts is the file's own, not its key's`() = runTest {
        val key = """<KeyInfo><enc:EncryptedKey><enc:EncryptionMethod Algorithm="http://www.w3.org/2001/04/xmlenc#rsa-1_5"/><enc:CipherData><enc:CipherReference URI="OEBPS/c1.xhtml"/></enc:CipherData></enc:EncryptedKey></KeyInfo>"""
        val data = """<enc:EncryptedData>$key<enc:EncryptionMethod Algorithm="http://www.idpf.org/2008/embedding"/><enc:CipherData><enc:CipherReference URI="OEBPS/f.otf"/></enc:CipherData></enc:EncryptedData>"""
        assertEquals("opened: [Two]", outcome(encryption(data), noise))
    }

    @Test
    fun `a malformed encryption xml does not stop a book that opens`() = runTest {
        for (bytes in listOf(
            ByteArray(0), Random(3).nextBytes(500), "<encryption><<<".toByteArray(), "not xml".toByteArray(),
            "<encryption><EncryptedData/><EncryptedData><CipherData/></EncryptedData><EncryptedData><CipherData><CipherReference/></CipherData></EncryptedData></encryption>".toByteArray(),
            encryption(encrypted("%zz"), encrypted(""), encrypted("../..")),
        )) assertEquals(String(bytes), opened, outcome(bytes))
        assertEquals(opened, outcome(null))
    }
}

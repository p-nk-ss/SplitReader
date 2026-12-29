package com.example.splitreader.domain.parser

import android.app.Application
import android.net.Uri
import androidx.test.core.app.ApplicationProvider
import com.example.splitreader.domain.model.Book
import com.example.splitreader.domain.parser.TestEpub.doc
import com.example.splitreader.domain.parser.TestEpub.html
import com.example.splitreader.domain.parser.TestEpub.picture
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** How an EPUB's own paths (manifest hrefs, picture `src`s, the cover) lead to the files in the archive. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class EpubParserPathsTest {
    @get:Rule val tmp = TemporaryFolder()

    private suspend fun parse(uri: Uri): Book = EpubParser().parse(uri, ApplicationProvider.getApplicationContext())

    /** The content of the picture shown for `<img src>`, stored in the archive as [entry]; null = no picture. */
    private suspend fun shown(entry: String, src: String): String? {
        val body = """<h1>One</h1><p>Text.</p><div><img src="$src" alt="a picture"/></div>"""
        val book = parse(TestEpub.write(
            tmp.root,
            listOf("OEBPS/c0.xhtml" to html(body).toByteArray(), "OEBPS/$entry" to picture("RED")),
            manifest = doc("c0", "c0.xhtml"), spine = listOf("c0"),
        ))
        return book.chapters.single().images.singleOrNull()?.let { TestEpub.content(it.path) }
    }

    // ── `+` is a plus (form encoding's "+ = space" is not URL path encoding) ──

    @Test
    fun `a plus in a picture's src is a plus`() = runTest {
        assertEquals("RED", shown("a+b.png", "a+b.png"))
    }

    @Test
    fun `an encoded plus and an encoded space are read as before`() = runTest {
        assertEquals("RED", shown("a+b.png", "a%2Bb.png"))
        assertEquals("RED", shown("a b.png", "a%20b.png"))
    }

    @Test
    fun `a src with a malformed escape is taken as it is written`() = runTest {
        assertEquals("RED", shown("50%+x.png", "50%+x.png"))
        assertEquals("RED", shown("a%2.png", "a%2.png"))
    }

    @Test
    fun `a plus in the cover's href is a plus`() = runTest {
        val book = parse(TestEpub.write(
            tmp.root,
            listOf("OEBPS/c0.xhtml" to html("<h1>One</h1><p>Text.</p>").toByteArray(), "OEBPS/img/a+b.png" to picture("RED")),
            manifest = doc("c0", "c0.xhtml") + """<item id="i" href="./img/a+b.png" media-type="image/png" properties="cover-image"/>""",
            spine = listOf("c0"),
        ))
        assertNotNull("no cover", book.coverPath)
        assertEquals("RED", TestEpub.content(book.coverPath!!))
    }
}

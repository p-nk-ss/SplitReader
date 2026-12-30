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

    // ── ...and only when that leads nowhere, the space some tools write a plus for ──

    @Test
    fun `a plus written for a space still shows the picture, in any case and by name alone`() = runTest {
        assertEquals("RED", shown("a b.png", "a+b.png"))
        assertEquals("RED", shown("A b.png", "a+B.png"))
        assertEquals("RED", shown("img/a b.png", "a+b.png"))
    }

    @Test
    fun `the plus goes before the space through every step of the lookup`() = runTest {
        // Found as a plus only by its name in another folder; as a space, exactly where the src says.
        val body = """<h1>One</h1><p>Text.</p><div><img src="a+b.png" alt="a picture"/></div>"""
        val book = parse(TestEpub.write(
            tmp.root,
            listOf("OEBPS/c0.xhtml" to html(body).toByteArray(), "OEBPS/a b.png" to picture("SPACE"), "OEBPS/img/a+b.png" to picture("PLUS")),
            manifest = doc("c0", "c0.xhtml"), spine = listOf("c0"),
        ))
        assertEquals("PLUS", TestEpub.content(book.chapters.single().images.single().path))
    }

    @Test
    fun `a plus written for a space in the cover's href, the cover page not repeated`() = runTest {
        val book = parse(TestEpub.write(
            tmp.root,
            listOf(
                "OEBPS/cover.xhtml" to html("""<div><img src="a%20b.png" alt="Cover"/></div>""").toByteArray(),
                "OEBPS/c0.xhtml" to html("<h1>One</h1><p>Text.</p>").toByteArray(), "OEBPS/a b.png" to picture("RED"),
            ),
            manifest = doc("cv", "cover.xhtml") + doc("c0", "c0.xhtml") +
                """<item id="i" href="a+b.png" media-type="image/png" properties="cover-image"/>""",
            spine = listOf("cv", "c0"),
        ))
        assertEquals("RED", TestEpub.content(book.coverPath!!))
        assertEquals("the cover is not shown twice", 0, book.chapters.single().images.size)
    }

    /** A book of these pages, whose cover, [cover] in the manifest, is stored as "a+b.png"; page n's file is "p n.xhtml" for [found]. */
    private suspend fun coverBook(vararg pages: String, cover: String = "a+b.png", found: Boolean = false, stored: Boolean = true): Book = parse(TestEpub.write(
        tmp.root,
        pages.mapIndexed { n, body -> (if (found) "OEBPS/p $n.xhtml" else "OEBPS/p$n.xhtml") to html(body).toByteArray() } +
            ("OEBPS/c.png" to picture("BLUE")) + (if (stored) listOf("OEBPS/a+b.png" to picture("RED")) else emptyList()),
        manifest = pages.indices.joinToString("") { doc("p$it", if (found) "p%20$it.xhtml" else "p$it.xhtml") } +
            """<item id="i" href="$cover" media-type="image/png" properties="cover-image"/>""",
        spine = pages.indices.map { "p$it" },
    ))

    private fun pictures(book: Book) = book.chapters.map { c -> c.images.map { TestEpub.content(it.path) } }

    @Test
    fun `a book of nothing but its cover, spelled otherwise, keeps the chapter it had`() = runTest {
        val page = """<div><img src="a%2Bb.png" alt=""/></div>"""
        val only = coverBook(page)
        assertEquals(listOf(listOf("RED")), pictures(only))
        assertEquals(1, only.earlier.chapterCount)
        // It is the cover all the same: beside anything else it is not repeated.
        val more = coverBook(page, """<div><img src="c.png" alt=""/></div>""")
        assertEquals(listOf(listOf("BLUE")), pictures(more))
        assertEquals(1, more.earlier.chapterCount)
        assertEquals(listOf(emptyList<String>()), pictures(coverBook(page, "<h1>One</h1><p>Text.</p>")))
    }

    @Test
    fun `a book of nothing but its cover, spelled alike or not there, had no chapter`() = runTest {
        for (book in listOf(
            coverBook("""<div><img src="a+b.png" alt=""/></div>"""),
            coverBook("""<div><img src="a%2Bb.png" alt=""/></div>""", found = true),
            coverBook("""<div><img src="a%2Bb.png" alt=""/></div>""", stored = false),
        )) {
            assertEquals(emptyList<List<String>>(), pictures(book))
            assertEquals(0, book.earlier.chapterCount)
        }
    }

    @Test
    fun `a page's picture that reaches the cover's file only through another spelling stays`() = runTest {
        val text = "<h1>One</h1><p>Text.</p>"
        for (src in listOf("A+B.PNG", "other/a+b.png")) {
            val page = """<div><img src="$src" alt=""/></div>"""
            assertEquals(src, listOf(listOf("RED")), pictures(coverBook(page, text)))
            // A page found only by the resolved href was not there before: it repeats nothing.
            assertEquals(src, listOf(emptyList<String>()), pictures(coverBook(page, text, found = true)))
        }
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

    // ── Spine hrefs ──

    private fun chapter(title: String, extra: String = "") = html("<h1>$title</h1><p>Text of $title.</p>$extra").toByteArray()

    private fun titles(book: Book) = book.chapters.map { it.title }

    /** "One" and "Three" stand where their hrefs say; "Two", between them, is stored as [entry] and named by [href]. */
    private suspend fun titles(entry: String, href: String, opfPath: String = "OEBPS/content.opf"): List<String> {
        val dir = opfPath.substringBeforeLast('/')
        return titles(parse(TestEpub.write(
            tmp.root,
            listOf("$dir/c1.xhtml" to chapter("One"), entry to chapter("Two"), "$dir/c3.xhtml" to chapter("Three")),
            manifest = doc("c1", "c1.xhtml") + doc("c2", href) + doc("c3", "c3.xhtml"),
            spine = listOf("c1", "c2", "c3"),
            opfPath = opfPath,
        )))
    }

    private val all = listOf("One", "Two", "Three")

    @Test
    fun `a spine href written as the entry's name is read`() = runTest {
        assertEquals(all, titles("OEBPS/Text/ch2.xhtml", "Text/ch2.xhtml"))
        assertEquals(all, titles("OEBPS/Text/ch 2.xhtml", "Text/ch 2.xhtml"))
    }

    @Test
    fun `a percent-encoded space in a spine href`() = runTest {
        assertEquals(all, titles("OEBPS/Text/ch 2.xhtml", "Text/ch%202.xhtml"))
    }

    @Test
    fun `a percent-encoded Cyrillic spine href`() = runTest {
        assertEquals(all, titles("OEBPS/\u0413\u043b\u0430\u0432\u0430.xhtml", "%D0%93%D0%BB%D0%B0%D0%B2%D0%B0.xhtml"))
    }

    @Test
    fun `a spine href with an encoded character and a plus`() = runTest {
        assertEquals(all, titles("OEBPS/a+b c.xhtml", "a+b%20c.xhtml"))
    }

    @Test
    fun `a plus written for a space in a spine href`() = runTest {
        assertEquals(all, titles("OEBPS/Text/ch 2.xhtml", "Text/ch+2.xhtml"))
        assertEquals(all, titles("OEBPS/Text/Ch 2.xhtml", "text/ch+2.xhtml"))
        val both = listOf("a b.xhtml" to "space", "A+b.xhtml" to "plus")
        assertEquals("the plus first, in any case", listOf("plus"), read(both, listOf("a+b.xhtml#x")))
    }

    @Test
    fun `a spine href out of the package's folder`() = runTest {
        assertEquals(all, titles("OEBPS/Text/ch2.xhtml", "../Text/ch2.xhtml", opfPath = "OEBPS/package/content.opf"))
    }

    @Test
    fun `a spine href that starts with a dot`() = runTest {
        assertEquals(all, titles("OEBPS/ch2.xhtml", "./ch2.xhtml"))
    }

    @Test
    fun `a spine href in another case`() = runTest {
        assertEquals(all, titles("OEBPS/Text/Ch2.xhtml", "text/ch2.xhtml"))
    }

    @Test
    fun `a spine href with a fragment`() = runTest {
        assertEquals(all, titles("OEBPS/ch2.xhtml", "ch2.xhtml#start"))
    }

    /** The hrefs of [spine] over the archive's [files] (path under OEBPS to title). */
    private suspend fun read(files: List<Pair<String, String>>, spine: List<String>, nav: String = ""): List<String> =
        titles(parse(TestEpub.write(
            tmp.root,
            files.map { (name, title) -> "OEBPS/$name" to chapter(title) },
            manifest = nav + spine.withIndex().joinToString("") { (i, href) -> doc("c$i", href) },
            spine = spine.indices.map { "c$it" } + (if (nav.isEmpty()) emptyList() else listOf("nav")),
        )))

    @Test
    fun `the name as written goes before the decoded one, the decoded one before another case`() = runTest {
        val files = listOf("A 1.xhtml" to "upper", "a 1.xhtml" to "decoded", "a%201.xhtml" to "as written")
        assertEquals(listOf("as written"), read(files, listOf("a%201.xhtml")))
        assertEquals(listOf("decoded"), read(files.dropLast(1), listOf("a%201.xhtml")))
    }

    @Test
    fun `a file two spine items now lead to is read once, at the first of them`() = runTest {
        val files = listOf("a.xhtml" to "A", "b.xhtml" to "B")
        assertEquals(listOf("A", "B"), read(files, listOf("a.xhtml#one", "b.xhtml", "a.xhtml#two")))
    }

    @Test
    fun `a file read today keeps its place and is not read again through another href`() = runTest {
        val files = listOf("a.xhtml" to "A", "b.xhtml" to "B")
        assertEquals("the file comes later in the spine", listOf("B", "A"), read(files, listOf("./a.xhtml", "b.xhtml", "a.xhtml")))
        assertEquals("the file comes earlier in the spine", listOf("A", "B"), read(files, listOf("a.xhtml", "b.xhtml", "a.xhtml#end", "A.XHTML")))
    }

    @Test
    fun `a file the spine names twice as it is written is read twice, as before`() = runTest {
        assertEquals(listOf("A", "B", "A"), read(listOf("a.xhtml" to "A", "b.xhtml" to "B"), listOf("a.xhtml", "b.xhtml", "a.xhtml")))
    }

    @Test
    fun `the navigation document does not become a chapter through another href`() = runTest {
        val files = listOf("nav.xhtml" to "Contents", "a.xhtml" to "A")
        val nav = doc("nav", "nav.xhtml", "properties=\"nav\"")
        assertEquals(listOf("A"), read(files, listOf("nav.xhtml#toc", "a.xhtml"), nav))
        assertEquals("its own href is resolved too", listOf("A"), read(files, listOf("nav.xhtml#toc", "a.xhtml"), doc("nav", "./nav.xhtml", "properties=\"nav\"")))
    }

    @Test
    fun `a found chapter's pictures are looked up from the folder its file is in`() = runTest {
        val img = """<div><img src="p.png" alt="a picture"/></div>"""
        val book = parse(TestEpub.write(
            tmp.root,
            listOf(
                // The same name elsewhere, first in the archive: what a lookup by name alone would show.
                "OEBPS/Other/p.png" to picture("WRONG"),
                "OEBPS/My Text/p.png" to picture("RIGHT"),
                "OEBPS/My Text/ch1.xhtml" to chapter("One", img),
            ),
            manifest = doc("c1", "../My%20Text/ch1.xhtml"), spine = listOf("c1"), opfPath = "OEBPS/package/content.opf",
        ))
        assertEquals("RIGHT", TestEpub.content(book.chapters.single().images.single().path))
    }

    @Test
    fun `a found cover page does not repeat the library cover in chapter 1`() = runTest {
        // The manifest is in lower case throughout; the page names the picture as the archive does.
        val book = parse(TestEpub.write(
            tmp.root,
            listOf(
                "OEBPS/Text/Cover.xhtml" to html("""<div><img src="../Images/Cover.png" alt="Cover"/></div>""").toByteArray(),
                "OEBPS/Images/Cover.png" to picture("COVER"),
                "OEBPS/Text/ch1.xhtml" to chapter("One"),
            ),
            manifest = doc("cover", "text/cover.xhtml") + doc("c1", "Text/ch1.xhtml") +
                """<item id="i" href="images/cover.png" media-type="image/png" properties="cover-image"/>""",
            spine = listOf("cover", "c1"),
        ))
        assertEquals("COVER", TestEpub.content(book.coverPath!!))
        assertEquals(listOf("One"), titles(book))
        assertEquals(emptyList<String>(), book.chapters[0].images.map { TestEpub.content(it.path) })
    }
}

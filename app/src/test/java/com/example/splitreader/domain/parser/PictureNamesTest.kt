package com.example.splitreader.domain.parser

import android.app.Application
import android.net.Uri
import androidx.test.core.app.ApplicationProvider
import com.example.splitreader.data.local.AppPrivateBookFiles
import com.example.splitreader.domain.model.Book
import com.example.splitreader.domain.parser.TestEpub.doc
import com.example.splitreader.domain.parser.TestEpub.html
import com.example.splitreader.domain.parser.TestEpub.picture
import com.example.splitreader.domain.parser.util.stableId
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.io.File
import java.util.Base64

/**
 * Two pictures of one book whose file names come out the same must not overwrite each other, and a
 * picture that had its name to itself keeps it: books are parsed again on every open, and the files
 * of an owned book are found by name.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class PictureNamesTest {
    @get:Rule val tmp = TemporaryFolder()

    private val context: Application get() = ApplicationProvider.getApplicationContext()

    /** One chapter per picture (its path under OEBPS); a picture's content is that path. */
    private fun epub(paths: List<String>, uses: List<String> = paths, cover: String? = null): Uri = TestEpub.write(
        tmp.root,
        uses.mapIndexed { i, p -> "OEBPS/c$i.xhtml" to html("""<h1>C$i</h1><p>Text.</p><div><img src="$p" alt="a picture"/></div>""").toByteArray() } +
            paths.map { "OEBPS/$it" to picture(it) },
        manifest = uses.indices.joinToString("") { doc("c$it", "c$it.xhtml") } +
            (cover?.let { """<item id="cover-image" href="$it" media-type="image/png"/>""" } ?: ""),
        spine = uses.indices.map { "c$it" },
    )

    private fun fb2(ids: List<String>): Uri {
        val f = File(tmp.root, "b${System.nanoTime()}.fb2")
        f.writeText(
            """<?xml version="1.0" encoding="utf-8"?><FictionBook xmlns:l="http://www.w3.org/1999/xlink"><body>""" +
                ids.joinToString("") { """<section><p>Text.</p><image l:href="#$it"/></section>""" } + "</body>" +
                ids.joinToString("") { """<binary id="$it" content-type="image/png">${Base64.getEncoder().encodeToString(picture(it))}</binary>""" } +
                "</FictionBook>",
        )
        return Uri.fromFile(f)
    }

    private suspend fun parse(uri: Uri): Book =
        (if (uri.path!!.endsWith(".fb2")) Fb2Parser() else EpubParser()).parse(uri, context)

    private fun shown(book: Book) = book.chapters.map { TestEpub.content(it.images.single().path) }

    /** The picture files of [uri] on disk, without the book's own prefix. */
    private fun files(uri: Uri): Set<String> {
        val prefix = stableId(uri.toString()) + "_"
        return File(context.filesDir, "images").list().orEmpty().filter { it.startsWith(prefix) }.map { it.removePrefix(prefix) }.toSet()
    }

    @Test
    fun `pictures with names of their own keep them`() = runTest {
        val uri = epub(listOf("a/p1.png", "b/p2.png"))
        assertEquals(listOf("a/p1.png", "b/p2.png"), shown(parse(uri)))
        assertEquals(setOf("p1.png.png", "p2.png.png"), files(uri))
    }

    @Test
    fun `one name in two folders - each picture is shown, the first keeps the plain name`() = runTest {
        val uri = epub(listOf("a/p.png", "b/p.png"))
        assertEquals(listOf("a/p.png", "b/p.png"), shown(parse(uri)))
        assertEquals(setOf("p.png.png", "p.png_${stableId("OEBPS/b/p.png")}.png"), files(uri))
    }

    @Test
    fun `names that differ only in letters a file name cannot keep`() = runTest {
        val paths = listOf("\u0440\u0438\u0441.png", "\u0434\u043e\u043c.png", "a b.png", "a_b.png")
        assertEquals(paths, shown(parse(epub(paths))))
        assertEquals(paths, shown(parse(fb2(paths))))
    }

    @Test
    fun `names equal as far as a file name goes`() = runTest {
        val paths = listOf("x".repeat(90) + "1.png", "x".repeat(90) + "2.png", "x".repeat(90) + "3.png")
        val uri = epub(paths)
        val book = parse(uri)
        assertEquals(paths, shown(book))
        assertTrue("a name has got longer: ${files(uri)}", files(uri).all { it.length + 17 <= 104 })
    }

    @Test
    fun `an fb2 whose binaries have names of their own keeps them`() = runTest {
        val uri = fb2(listOf("one", "two"))
        assertEquals(listOf("one", "two"), shown(parse(uri)))
        assertEquals(setOf("one.png", "two.png"), files(uri))
    }

    @Test
    fun `a picture already named like the replacement gets another name`() = runTest {
        val crafted = "a_b_${stableId("a_b")}"
        for (ids in listOf(listOf(crafted, "a b", "a_b"), listOf("a b", "a_b", crafted))) {
            assertEquals(ids, shown(parse(fb2(ids))))
        }
    }

    @Test
    fun `another parse gives every picture the same file and leaves no other`() = runTest {
        for (uri in listOf(epub(listOf("a/p.png", "b/p.png", "c/p.png")), fb2(listOf("a b", "a_b", "a-b")))) {
            val first = parse(uri)
            val firstFiles = files(uri)
            val second = parse(uri)
            assertEquals(first.chapters.map { it.images }, second.chapters.map { it.images })
            assertEquals(firstFiles, files(uri))
            assertEquals(3, firstFiles.size)
        }
    }

    @Test
    fun `a picture used many times is one file, also beside another of its name`() = runTest {
        val uri = epub(listOf("a/p.png", "b/p.png"), uses = listOf("a/p.png", "b/p.png", "a/p.png", "b/p.png"))
        assertEquals(listOf("a/p.png", "b/p.png", "a/p.png", "b/p.png"), shown(parse(uri)))
        assertEquals(2, files(uri).size)
    }

    /**
     * The file of a plain name may be another picture's: the last one of that name of an older version,
     * or the only one while the chapter with the first was not found. When the new file cannot be
     * written, a picture may keep only its own.
     */
    @Test
    fun `a picture that cannot be written does not show another's file of that name`() = runTest {
        val images = File(context.filesDir, "images").apply { mkdirs() }
        for (uri in listOf(epub(listOf("b/p.png", "a/p.png")), fb2(listOf("a b", "a_b")))) {
            val isEpub = uri.path!!.endsWith(".epub")
            val plain = File(images, stableId(uri.toString()) + if (isEpub) "_p.png.png" else "_a_b.png")
            // A directory in the temp's place: the write throws, as on a full disk.
            File(images, "blocked.part-test/keep").apply { parentFile!!.mkdirs(); writeText("x") }
            val blocked: (File) -> String = { "blocked.part-test" }
            suspend fun shownWithNoSpace(): List<String?> =
                (if (isEpub) EpubParser().apply { tempNameFor = blocked } else Fb2Parser(blocked)).parse(uri, context)
                    .chapters.map { ch -> ch.images.singleOrNull()?.let { TestEpub.content(it.path) } }

            plain.writeBytes(picture(if (isEpub) "a/p.png" else "a_b"))
            assertEquals("the second picture's file", listOf(null, null), shownWithNoSpace())
            plain.writeBytes(picture(if (isEpub) "b/p.png" else "a b"))
            assertEquals("its own", listOf(if (isEpub) "b/p.png" else "a b", null), shownWithNoSpace())
        }
    }

    @Test
    fun `the cover is its own picture when another has its name`() = runTest {
        val book = parse(epub(listOf("a/p.png", "b/p.png"), cover = "b/p.png"))
        assertEquals("b/p.png", TestEpub.content(book.coverPath!!))
        assertEquals(listOf("a/p.png", "b/p.png"), shown(book))
    }

    @Test
    fun `the replacement name is still a file of its book for the sweep and the delete`() = runTest {
        val uri = epub(listOf("a/p.png", "b/p.png"))
        parse(uri)
        val old = System.currentTimeMillis() - 2 * 60 * 60 * 1000L
        File(context.filesDir, "images").listFiles()!!.forEach { it.setLastModified(old) }
        val bookFiles = AppPrivateBookFiles(context)
        bookFiles.sweepOrphans(listOf(uri.toString()))
        assertEquals("the library's book keeps both", 2, files(uri).size)
        bookFiles.sweepOrphans(emptyList())
        assertEquals("an orphan leaves nothing", emptySet<String>(), files(uri))
        parse(uri)
        bookFiles.deleteFor(uri.toString())
        assertEquals("a deleted book leaves nothing", emptySet<String>(), files(uri))
    }
}

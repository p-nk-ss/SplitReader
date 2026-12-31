package com.example.splitreader.data.catalog

import android.app.Application
import androidx.test.core.app.ApplicationProvider
import com.example.splitreader.data.repository.CatalogRepositoryImpl
import com.example.splitreader.domain.model.CatalogBook
import com.example.splitreader.domain.model.CatalogSource
import kotlinx.coroutines.test.runTest
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/**
 * Standard Ebooks answers a book download with a human check, so the app lists its books with their
 * page (opened in the browser) and never asks for a file. The slug comes from a web page: nothing but
 * a path under `https://standardebooks.org/ebooks/` may come of it.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class StandardEbooksPageTest {

    private val requested = mutableListOf<String>()

    /** Answers every request with [html], without touching the network. */
    private fun client(html: String) = StandardEbooksCatalogClient(
        OkHttpClient.Builder().addInterceptor { chain ->
            requested += chain.request().url.toString()
            Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(200).message("OK")
                .body(html.toResponseBody("text/html".toMediaType())).build()
        }.build(),
        EpubDownloader(ApplicationProvider.getApplicationContext()),
    )

    private fun item(about: String, title: String) =
        """<li typeof="schema:Book" about="$about"><p><span property="schema:name">$title</span></p></li>"""

    @Test fun `a listed book has its page and no file`() = runTest {
        val books = client("<ol>${item("/ebooks/jane-austen/emma", "Emma")}</ol>").search("emma", 1).books

        assertEquals(listOf("jane-austen/emma"), books.map { it.id })
        assertEquals("https://standardebooks.org/ebooks/jane-austen/emma", books.single().pageUrl)
        assertEquals(null, books.single().epubUrl)
    }

    @Test fun `a slug of three plain segments has its page`() {
        assertEquals(
            "https://standardebooks.org/ebooks/italo-svevo/confessions-of-zeno/beryl-de-zoete",
            standardEbooksPageUrl("italo-svevo/confessions-of-zeno/beryl-de-zoete"),
        )
    }

    @Test fun `a slug that is no plain path has no page`() {
        val hostile = listOf(
            "", "/", "emma", "jane-austen/", "/emma", "jane-austen//emma", "..", "../emma", "jane-austen/..",
            "jane-austen/../../donate", "./emma", "jane-austen/emma?x=1", "jane-austen/emma#x",
            "jane-austen/%2e%2e", "jane-austen/em ma", "jane-austen/emma\n", "jane-austen\\emma",
            "https://example.com/emma", "//example.com/emma", "javascript:alert(1)/x", "a@example.com/emma",
            "jane-austen/\u00E9mma", "jane-austen/emma/downloads/emma.epub",
        )
        assertEquals(emptyList<String>(), hostile.filter { standardEbooksPageUrl(it) != null })
    }

    @Test fun `a listing item with a hostile slug is skipped`() = runTest {
        val html = "<ol>" + item("https://example.com/jane-austen/emma", "Elsewhere") +
            item("/ebooks/../donate/now", "Up") + item("https://standardebooks.org/ebooks/jane-austen/emma", "Emma") + "</ol>"

        assertEquals(listOf("jane-austen/emma"), client(html).search("", 1).books.map { it.id })
    }

    @Test fun `no download of a Standard Ebooks book reaches the site, whatever address it carries`() = runTest {
        val repository = CatalogRepositoryImpl(mapOf(CatalogSource.STANDARD_EBOOKS to client("PK")))
        val listed = CatalogBook(CatalogSource.STANDARD_EBOOKS, "a/b", "T", "A", emptyList(), null, pageUrl = "https://example.invalid/a/b")

        for (book in listOf(listed, listed.copy(epubUrl = "https://example.invalid/b.epub", pageUrl = null))) {
            assertTrue(runCatching { repository.downloadEpub(book) }.exceptionOrNull() is IllegalStateException)
        }
        assertEquals(emptyList<String>(), requested)
    }
}

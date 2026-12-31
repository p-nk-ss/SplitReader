package com.example.splitreader.data.catalog

import android.app.Application
import androidx.test.core.app.ApplicationProvider
import com.example.splitreader.domain.catalog.CatalogNotABookException
import com.example.splitreader.domain.model.CatalogSource
import kotlinx.coroutines.test.runTest
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Response
import okhttp3.ResponseBody
import okhttp3.ResponseBody.Companion.asResponseBody
import okhttp3.ResponseBody.Companion.toResponseBody
import okio.Buffer
import okio.ForwardingSource
import okio.buffer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.io.File
import java.io.IOException

/** A catalog's answer takes the book's file name only when it is a ZIP; nothing else leaves a file. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class EpubDownloaderTest {

    private val context: Application get() = ApplicationProvider.getApplicationContext()
    private val folder get() = File(context.filesDir, "catalog/gutenberg")
    private var requests = 0

    @Before fun clean() { File(context.filesDir, "catalog").deleteRecursively() }

    private fun body(text: String): ResponseBody = text.toResponseBody("text/html".toMediaType())

    private suspend fun download(
        body: ResponseBody, downloader: EpubDownloader = EpubDownloader(context),
    ) = downloader.download(
        "https://example.invalid/84.epub",
        OkHttpClient.Builder().addInterceptor { chain ->
            requests++
            Response.Builder().request(chain.request()).protocol(Protocol.HTTP_1_1).code(200).message("OK")
                .body(body).build()
        }.build(),
        CatalogSource.GUTENBERG, "84",
    )

    private fun files() = folder.list().orEmpty().toList()

    @Test fun `an answer that is no ZIP is a web page, and nothing of it is kept`() = runTest {
        for (answer in listOf("<!DOCTYPE html><html>Are you human?</html>", "", "P", "<PK")) {
            val e = runCatching { download(body(answer)) }.exceptionOrNull()

            assertTrue("$answer: $e", e is CatalogNotABookException)
            assertEquals("The catalog sent a web page instead of the book. Try again later.", e?.message)
            assertEquals(answer, emptyList<String>(), files())
        }
    }

    @Test fun `a ZIP takes the book's name, and is not asked for again`() = runTest {
        val uri = download(body("PK one"))
        assertEquals(listOf("84.epub"), files())
        assertEquals("PK one", File(uri.path!!).readText())

        assertEquals(uri, download(body("<html>")))
        assertEquals("an owned file is never replaced", "PK one", File(uri.path!!).readText())
        assertEquals(1, requests)
    }

    @Test fun `a download cut short keeps nothing`() = runTest {
        val cut = object : ForwardingSource(Buffer()) {
            var sent = false
            override fun read(sink: Buffer, byteCount: Long): Long {
                if (sent) throw IOException("cut")
                sent = true
                sink.writeUtf8("PK half")
                return 7
            }
        }
        val e = runCatching { download(cut.buffer().asResponseBody("application/epub+zip".toMediaType())) }.exceptionOrNull()

        assertEquals("cut", e?.message)
        assertEquals(emptyList<String>(), files())
    }

    @Test fun `a copy cut short after a failed rename keeps nothing, and the next tap asks again`() = runTest {
        val downloader = EpubDownloader(context)
        val copy = downloader.copy
        downloader.rename = { _, _ -> false }
        downloader.copy = { _, to ->
            to.writeText("PK ha")
            throw IOException("disk full")
        }
        val e = runCatching { download(body("PK whole"), downloader) }.exceptionOrNull()

        assertEquals("disk full", e?.message)
        assertEquals(emptyList<String>(), files())

        downloader.copy = copy
        val uri = download(body("PK whole"), downloader)
        assertEquals("PK whole", File(uri.path!!).readText())
        assertEquals(listOf("84.epub"), files())
        assertEquals(2, requests)
    }
}

package com.example.splitreader.data.catalog

import android.content.Context
import android.net.Uri
import com.example.splitreader.data.local.startsLikeZip
import com.example.splitreader.domain.catalog.CatalogNotABookException
import com.example.splitreader.domain.model.CatalogSource
import dagger.hilt.android.qualifiers.ApplicationContext
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import okhttp3.OkHttpClient
import okhttp3.Request
import java.io.File
import java.io.IOException
import javax.inject.Inject
import javax.inject.Singleton

/**
 * Shared atomic EPUB downloader for all catalog sources. Streams into a per-source subfolder of
 * `filesDir/catalog/` so ids from different sources never collide, downloading to a `.part` file
 * first and renaming on success (a failed/partial download never leaves a truncated `*.epub` that
 * the parser would later choke on). An answer that is no ZIP is a web page, not a book
 * ([CatalogNotABookException]). A download that fails leaves nothing. Idempotent: returns the existing file if already downloaded.
 */
@Singleton
class EpubDownloader @Inject constructor(
    @ApplicationContext private val context: Context,
) {
    /** The last step's file calls; a test puts failing ones here. */
    internal var rename: (File, File) -> Boolean = File::renameTo
    internal var copy: (File, File) -> Unit = { from, to -> from.copyTo(to, overwrite = true) }

    suspend fun download(
        url: String,
        client: OkHttpClient,
        source: CatalogSource,
        fileId: String,
    ): Uri = withContext(Dispatchers.IO) {
        val target = targetFile(source, fileId)
        target.parentFile?.mkdirs()
        // Reuse only a genuine zip; a stale HTML/partial file (e.g. an interstitial saved as .epub)
        // is re-downloaded instead of being handed to the parser again.
        if (target.exists() && target.length() > 0 && looksLikeZip(target)) {
            return@withContext Uri.fromFile(target)
        }

        val request = Request.Builder().url(url).build()
        client.newCall(request).execute().use { response ->
            if (!response.isSuccessful) {
                throwIfUnavailable(source, response.code)
                throw IOException("Download failed: HTTP ${response.code}")
            }
            val body = response.body ?: throw IOException("Empty response body")
            val tmp = File(target.parentFile, "${target.nameWithoutExtension}.epub.part")
            try {
                body.byteStream().use { input ->
                    tmp.outputStream().use { output -> input.copyTo(output) }
                }
                if (!looksLikeZip(tmp)) throw CatalogNotABookException()
                if (!rename(tmp, target)) {
                    try {
                        copy(tmp, target)
                    } catch (e: Throwable) {
                        target.delete() // cut short it still begins like a ZIP, and would be reused
                        throw e
                    }
                }
            } finally {
                tmp.delete() // gone already after a rename
            }
        }
        Uri.fromFile(target)
    }

    /**
     * The deterministic on-disk location for [source]/[fileId] — pure path computation, no I/O, so
     * callers can learn a catalog book's identity (e.g. to check if it's already in the library)
     * without downloading it.
     */
    fun localUri(source: CatalogSource, fileId: String): Uri = Uri.fromFile(targetFile(source, fileId))

    private fun targetFile(source: CatalogSource, fileId: String): File {
        val dir = File(File(context.filesDir, "catalog"), source.name.lowercase())
        // Ids may contain '/' (Standard Ebooks slugs) — flatten to a safe file name.
        val safeName = fileId.replace(Regex("""[^A-Za-z0-9._-]"""), "_")
        return File(dir, "$safeName.epub")
    }

    /** True if [file] starts with the ZIP local-file-header magic "PK" — i.e. looks like an EPUB. */
    private fun looksLikeZip(file: File): Boolean =
        runCatching { file.startsLikeZip() }.getOrDefault(false)
}

package com.example.splitreader.golden

import android.content.Context
import android.content.ContextWrapper
import android.net.Uri
import androidx.test.core.app.ApplicationProvider
import com.example.splitreader.domain.model.Book
import com.example.splitreader.domain.model.ParseResult
import com.example.splitreader.domain.parser.BookParser
import com.example.splitreader.domain.parser.EpubParser
import com.example.splitreader.domain.parser.Fb2Parser
import com.example.splitreader.domain.parser.MobiParser
import com.example.splitreader.domain.usecase.ParseBookUseCase
import com.example.splitreader.fakes.FakeCrashReporter
import kotlinx.coroutines.flow.last
import java.io.File
import java.security.MessageDigest

/**
 * Parses a book exactly as the app does — [ParseBookUseCase] over the three parsers `di/ParserModule`
 * binds, so the production `selectParser` picks the parser — and turns the result into a [GoldenBook].
 *
 * Needs a Robolectric test (the parsers read through the `ContentResolver`). Every file a parser writes
 * (cover, pictures, scratch folders) goes under [export]'s `workDir`, never into the app's real
 * files/cache dirs, so one export never sees another's leftovers.
 */
object GoldenExporter {

    private val bookExtensions = setOf("epub", "fb2", "mobi", "azw3")

    /** The book files directly in [dir] (not recursive; `full-features.xml` is not one), sorted by name. */
    fun booksIn(dir: File): List<File> =
        dir.listFiles { f -> f.isFile && f.extension.lowercase() in bookExtensions }.orEmpty().sortedBy { it.name }

    /**
     * Any exception the parse raises becomes `fails = true` (the use case maps it to an error result);
     * `OutOfMemoryError` and cancellation are not exceptions it catches, so they propagate.
     */
    suspend fun export(file: File, workDir: File): GoldenBook =
        parse(file, workDir)?.let { golden(file.name, it) } ?: GoldenBook(file = file.name, fails = true)

    /** The book itself, or null when the parse raises an exception. */
    suspend fun parse(file: File, workDir: File): Book? {
        val context = WorkDirContext(ApplicationProvider.getApplicationContext(), workDir)
        val crashReporter = FakeCrashReporter()
        val parsers: Set<BookParser> = setOf(EpubParser(crashReporter), Fb2Parser(crashReporter), MobiParser(crashReporter))
        return when (val result = ParseBookUseCase(parsers, context, crashReporter)(Uri.fromFile(file)).last()) {
            is ParseResult.Success -> result.book
            is ParseResult.Error -> null
            else -> error("parse of ${file.name} ended in $result")
        }
    }

    private fun golden(fileName: String, book: Book): GoldenBook {
        val cover = book.coverPath?.let(::File)?.takeIf { it.exists() }
        return GoldenBook(
            file = fileName,
            fails = false,
            title = book.title,
            author = book.author,
            synopsis = book.synopsis,
            hasCover = cover != null,
            coverSha256 = cover?.let(::sha256),
            chapters = book.chapters.map { chapter ->
                GoldenChapter(
                    index = chapter.index,
                    title = chapter.title,
                    epigraphCount = chapter.epigraphCount,
                    paragraphs = chapter.paragraphs,
                    images = chapter.images.map { GoldenImage(it.anchorParagraph, sha256(File(it.path))) },
                )
            },
        )
    }

    private fun sha256(file: File): String =
        MessageDigest.getInstance("SHA-256").digest(file.readBytes()).joinToString("") { "%02x".format(it) }

    /** The app context with its files and cache dirs moved under [workDir]. */
    private class WorkDirContext(base: Context, workDir: File) : ContextWrapper(base) {
        private val files = File(workDir, "files").apply { mkdirs() }
        private val cache = File(workDir, "cache").apply { mkdirs() }
        override fun getFilesDir(): File = files
        override fun getCacheDir(): File = cache
        override fun getApplicationContext(): Context = this
    }
}

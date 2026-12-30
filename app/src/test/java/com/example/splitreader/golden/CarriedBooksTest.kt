package com.example.splitreader.golden

import android.app.Application
import android.content.Context
import android.net.Uri
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import com.example.splitreader.data.local.AppDatabase
import com.example.splitreader.data.local.BookEntity
import com.example.splitreader.data.local.BookmarkEntity
import com.example.splitreader.data.local.ReadingProgressManager
import com.example.splitreader.data.repository.BookLibraryRepositoryImpl
import com.example.splitreader.data.repository.BookmarkRepositoryImpl
import com.example.splitreader.domain.model.Book
import com.example.splitreader.domain.model.BookLayout
import com.example.splitreader.domain.model.ReadingPosition
import com.example.splitreader.domain.model.TranslationProvider
import com.example.splitreader.domain.parser.EpubParser
import com.example.splitreader.domain.usecase.CarryPlacesOverUseCase
import com.example.splitreader.domain.usecase.EndReadingSessionUseCase
import com.example.splitreader.domain.usecase.ParagraphLanguage
import com.example.splitreader.domain.usecase.ParseBookUseCase
import com.example.splitreader.domain.usecase.SaveWordUseCase
import com.example.splitreader.domain.usecase.ToggleBookmarkUseCase
import com.example.splitreader.domain.usecase.TranslateTextUseCase
import com.example.splitreader.fakes.FakeCrashReporter
import com.example.splitreader.fakes.FakeLanguageDetector
import com.example.splitreader.fakes.FakeReadingSessionRepository
import com.example.splitreader.fakes.FakeSavedWordRepository
import com.example.splitreader.fakes.FakeSpeechSynthesizer
import com.example.splitreader.fakes.FakeTranslationRepository
import com.example.splitreader.fakes.FakeTranslatorSettings
import com.example.splitreader.fakes.textAt
import com.example.splitreader.presentation.reader.MainDispatcherRule
import com.example.splitreader.presentation.reader.ReaderJump
import com.example.splitreader.presentation.reader.ReaderUiState
import com.example.splitreader.presentation.reader.ReaderViewModel
import com.example.splitreader.presentation.reader.pollUntil
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.runTest
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.io.File
import kotlin.time.Duration.Companion.minutes

/**
 * Real books, end to end: places and bookmarks in the numbers the parser of versionCode 32 gave the
 * paragraphs (`golden/v32`, or a corpus export of it), today's parse of the same file, the production
 * stores. Every bookmark is on the text it was on, and so is the reader, or at the start of the chapter
 * when that text was a quote at its top.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class CarriedBooksTest {
    @get:Rule val tmp = TemporaryFolder()
    @get:Rule val main = MainDispatcherRule()

    private val context: Context = ApplicationProvider.getApplicationContext()
    private val prefs = context.getSharedPreferences("reading_progress", Context.MODE_PRIVATE)
    private val places = ReadingProgressManager(context)
    private val crash = FakeCrashReporter()
    private lateinit var db: AppDatabase
    private lateinit var library: BookLibraryRepositoryImpl

    @Before
    fun setUp() {
        prefs.edit().clear().commit()
        db = Room.inMemoryDatabaseBuilder(context, AppDatabase::class.java).allowMainThreadQueries().build()
        library = BookLibraryRepositoryImpl(db.bookDao())
    }

    @After
    fun tearDown() = db.close()

    private val books = File("../e2e/books")
    private val v32 = File("../golden/v32")

    @Test
    fun `every bookmark and place in the fixture books is on the text it was on`() = runTest(main.dispatcher, timeout = 5.minutes) {
        val moved = check(books, v32)
        assertTrue("the fixtures move bookmarks, or this proves nothing: $moved", moved > 50)
    }

    /** `-PgoldenExtraDir=<books> -PgoldenExtraV32=<their export by the parser of versionCode 32>`. */
    @Test
    fun `corpus, every bookmark and place is on the text it was on`() = runTest(main.dispatcher, timeout = 30.minutes) {
        val dir = System.getProperty("golden.extraDir")?.takeIf { it.isNotBlank() }
        val export = System.getProperty("golden.extraV32")?.takeIf { it.isNotBlank() }
        assumeTrue("off (no -PgoldenExtraDir and -PgoldenExtraV32)", dir != null && export != null)
        println("corpus: ${check(File(requireNotNull(dir)), File(requireNotNull(export)))} bookmarks moved")
    }

    @Test
    fun `the reader opens a book of version 32 on the same text, with its bookmarks on theirs`() = runTest(main.dispatcher) {
        val file = File(tmp.root, "quotes-in-place.epub").also { File(books, it.name).copyTo(it) }
        val old = requireNotNull(GoldenBook.fromJson(File(v32, "quotes-in-place.epub.json").readText()).chapters)
        val uri = Uri.fromFile(file)
        oldRow(uri.toString())
        val marked = listOf(0 to 1, 0 to 3, 0 to 8) // a quote that opens the chapter, one that does not, its own text
        for ((c, p) in marked) db.bookmarkDao().insert(BookmarkEntity(bookUri = uri.toString(), chapterIndex = c, paragraphIndex = p))
        oldPlace(uri.toString(), ReadingPosition(0, 8, 21))
        val bookmarks = BookmarkRepositoryImpl(db.bookmarkDao())
        val detector = FakeLanguageDetector()
        val vm = ReaderViewModel(
            translateTextUseCase = TranslateTextUseCase(FakeTranslationRepository(), main.dispatcher, ParagraphLanguage(detector)),
            parseBookUseCase = ParseBookUseCase(setOf(EpubParser()), context, crash),
            saveWordUseCase = SaveWordUseCase(FakeSavedWordRepository()),
            toggleBookmarkUseCase = ToggleBookmarkUseCase(bookmarks),
            bookmarkRepository = bookmarks,
            endReadingSessionUseCase = EndReadingSessionUseCase(FakeReadingSessionRepository()),
            carryPlacesOver = CarryPlacesOverUseCase(places, library, crash, Dispatchers.IO),
            progressManager = places,
            languageDetector = detector,
            translatorSettings = FakeTranslatorSettings(current = TranslationProvider.QUICK_TRANSLATE),
            textToSpeechManager = FakeSpeechSynthesizer(),
            context = context,
        )
        backgroundScope.launch { vm.uiState.collect {} }

        vm.loadBook(uri)
        fun state() = vm.uiState.value as? ReaderUiState.Success
        assertTrue("opened with its bookmarks: ${vm.uiState.value}", pollUntil(20_000) { state()?.bookmarks?.size == 3 })

        val state = requireNotNull(state())
        assertEquals(old[0].paragraphs[8], state.book.textAt(state.position.chapter, state.position.paragraph))
        assertEquals(21, state.position.offset)
        assertEquals(ReaderJump(state.position), state.pendingJump)
        assertEquals(
            marked.map { (c, p) -> old[c].paragraphs[p] },
            state.bookmarks.sortedBy { it.id }.map { state.book.textAt(it.chapterIndex, it.paragraphIndex) },
        )
        assertEquals(emptyList<Any>(), crash.recorded)
    }

    private suspend fun oldRow(uri: String) = db.bookDao().insertNew(
        BookEntity(uri, "T", "A", null, 0L, 1, layoutVersion = BookLayout.V32)
    )

    private fun oldPlace(uri: String, at: ReadingPosition) = prefs.edit().remove("place_layout_$uri")
        .putInt("last_chapter_$uri", at.chapter).putInt("last_paragraph_$uri", at.paragraph).putInt("last_paragraph_offset_$uri", at.offset)
        .commit()

    /** Returns how many bookmarks were given other numbers. */
    private suspend fun check(books: File, exports: File): Int {
        var moved = 0
        val problems = mutableListOf<String>()
        for (export in exports.listFiles { f -> f.name.endsWith(".json") }.orEmpty().sortedBy { it.name }) {
            val old = GoldenBook.fromJson(export.readText())
            if (old.fails) continue
            val book = GoldenExporter.parse(File(books, old.file), tmp.newFolder()) ?: continue // protected.epub
            moved += check(old, book) { problems += "${old.file}: $it" }
        }
        assertTrue(problems.take(20).joinToString("\n"), problems.isEmpty())
        assertEquals(emptyList<Any>(), crash.recorded)
        return moved
    }

    private suspend fun check(old: GoldenBook, book: Book, problem: (String) -> Unit): Int {
        val chapters = requireNotNull(old.chapters)
        val uri = book.filePath
        val carryOver = CarryPlacesOverUseCase(places, library, crash, Dispatchers.Unconfined)
        // All of a small book's paragraphs, some hundreds of a big one's; always a chapter's first and last.
        val step = chapters.sumOf { it.paragraphs.size } / 400 + 1
        val marked = chapters.flatMapIndexed { c, chapter ->
            chapter.paragraphs.indices.filter { it % step == 0 || it == chapter.paragraphs.lastIndex }.map { c to it }
        }
        fun isOnItsText(c: Int, p: Int, text: String?) = text != null &&
            // A quote may be read with the block around it now.
            (text == chapters[c].paragraphs[p] || (p < chapters[c].epigraphCount && squeezed(chapters[c].paragraphs[p]) in squeezed(text)))

        oldRow(uri)
        marked.forEachIndexed { i, (c, p) ->
            db.bookmarkDao().insert(BookmarkEntity(bookUri = uri, chapterIndex = c, paragraphIndex = p, createdAt = i.toLong()))
        }
        carryOver(book)
        val now = db.bookmarkDao().observeForBook(uri).first().associateBy { it.createdAt.toInt() }
        val texts = now.values.mapNotNull { book.textAt(it.chapterIndex, it.paragraphIndex) }.toSet()
        var moved = 0
        for ((i, at) in marked.withIndex()) {
            val (c, p) = at
            val bookmark = now[i]
            if (bookmark == null) {
                // Its paragraph was there twice and an older bookmark holds it.
                if (texts.none { isOnItsText(c, p, it) }) problem("the bookmark on [$c, $p] is lost")
                continue
            }
            if (!isOnItsText(c, p, book.textAt(bookmark.chapterIndex, bookmark.paragraphIndex))) {
                problem("the bookmark on [$c, $p] '${chapters[c].paragraphs[p].take(40)}' is on [${bookmark.chapterIndex}, ${bookmark.paragraphIndex}]")
            }
            if (bookmark.chapterIndex != c || bookmark.paragraphIndex != p) moved++
        }

        for ((c, p) in marked) {
            oldPlace(uri, ReadingPosition(c, p, 21))
            carryOver(book)
            val place = places.getReadingPosition(uri)
            val isAtItsStart = p < chapters[c].epigraphCount && place.paragraph == 0 && place.offset == 0 &&
                place.chapter == book.earlier.placeOf(c, p)?.chapter
            val isOnIt = isOnItsText(c, p, book.textAt(place.chapter, place.paragraph)) &&
                place.offset == if (book.textAt(place.chapter, place.paragraph) == chapters[c].paragraphs[p]) 21 else 0
            if (!isAtItsStart && !isOnIt) problem("the place on [$c, $p] is at $place")
        }
        return moved
    }

    private fun squeezed(text: String) = text.filterNot { it.isWhitespace() }
}

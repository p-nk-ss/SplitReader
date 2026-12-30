package com.example.splitreader.data.repository

import android.app.Application
import android.content.Context
import android.content.ContextWrapper
import android.content.SharedPreferences
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import com.example.splitreader.data.local.AppDatabase
import com.example.splitreader.data.local.BookEntity
import com.example.splitreader.data.local.BookmarkEntity
import com.example.splitreader.data.local.NoteEntity
import com.example.splitreader.data.local.ReadingProgressManager
import com.example.splitreader.data.local.SavedWordEntity
import com.example.splitreader.domain.model.Book
import com.example.splitreader.domain.model.BookLayout
import com.example.splitreader.domain.model.CarriedMark
import com.example.splitreader.domain.model.CarriedPlace
import com.example.splitreader.domain.model.EarlierLayout
import com.example.splitreader.domain.model.ReadingPosition
import com.example.splitreader.domain.model.carriedMark
import com.example.splitreader.domain.repository.BookLibraryRepository
import com.example.splitreader.domain.repository.ReadingPreferences
import com.example.splitreader.domain.usecase.AddBookToLibraryUseCase
import com.example.splitreader.domain.usecase.CarriedOver
import com.example.splitreader.domain.usecase.CarryPlacesOverUseCase
import com.example.splitreader.domain.usecase.DeleteBookUseCase
import com.example.splitreader.domain.usecase.SameBook
import com.example.splitreader.fakes.FakeBookContentKeys
import com.example.splitreader.fakes.FakeBookFiles
import com.example.splitreader.fakes.FakeCrashReporter
import com.example.splitreader.fakes.FakeEntitlementRepository
import com.example.splitreader.fakes.lostIn
import com.example.splitreader.fakes.renumberedBook
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.io.IOException
import java.util.Collections
import java.util.concurrent.atomic.AtomicInteger

/**
 * What a reader saved under versionCode 32 is carried over to today's paragraph numbers once: with
 * the app killed, or a write failing, at any point; for removed books and books that come from another
 * folder; and without touching what was saved in today's numbers.
 *
 * A real database file and real SharedPreferences, the two stores that share no transaction. The state
 * of version 32 is written past the repositories: rows with `layoutVersion` 0, places without a mark.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class CarryPlacesOverTest {

    private val context: Context = ApplicationProvider.getApplicationContext()
    private val dbName = "carry-over.db"
    private lateinit var db: AppDatabase
    private lateinit var library: BookLibraryRepositoryImpl
    private val prefs: SharedPreferences = context.getSharedPreferences("reading_progress", Context.MODE_PRIVATE)
    private lateinit var places: ReadingProgressManager
    private val crash = FakeCrashReporter()
    private val keys = FakeBookContentKeys()

    private val uri = "content://media/document%3A1"
    private val otherUri = "content://downloads/msf%3A1"
    private val book = renumberedBook(uri)

    @Before
    fun setUp() {
        prefs.edit().clear().commit()
        context.getDatabasePath(dbName).delete()
        start()
    }

    /** Starts the app: everything held in memory is new. */
    private fun start() {
        db = Room.databaseBuilder(context, AppDatabase::class.java, dbName).allowMainThreadQueries().build()
        library = BookLibraryRepositoryImpl(db.bookDao())
        places = ReadingProgressManager(context)
    }

    private fun restart() {
        db.close()
        start()
    }

    @After
    fun tearDown() {
        db.close()
        context.getDatabasePath(dbName).delete()
    }

    private suspend fun open(
        book: Book = this.book,
        preferences: ReadingPreferences = places,
        library: BookLibraryRepository = this.library,
    ): CarriedOver = CarryPlacesOverUseCase(preferences, library, crash, Dispatchers.Unconfined)(book)

    private fun adding() = AddBookToLibraryUseCase(
        library, FakeEntitlementRepository(), SameBook(library, keys, places, FakeBookFiles(), Dispatchers.Unconfined),
    )

    private suspend fun oldRow(uri: String = this.uri, removedAt: Long? = null, contentKey: String? = null) = db.bookDao().insertNew(
        BookEntity(uri, "T", "A", null, 0L, 4, removedAt = removedAt, contentKey = contentKey, layoutVersion = BookLayout.V32)
    )

    /** As versionCode 32 wrote them. */
    private fun oldPlace(chapter: Int, paragraph: Int, offset: Int, progress: Float? = 0.5f, uri: String = this.uri) {
        prefs.edit()
            .putInt("last_chapter_$uri", chapter).putInt("last_paragraph_$uri", paragraph).putInt("last_paragraph_offset_$uri", offset)
            .apply { if (progress != null) putFloat("progress_$uri", progress) }
            .commit()
    }

    private suspend fun oldBookmarks(vararg at: Pair<Int, Int>, uri: String = this.uri) = at.forEachIndexed { i, (c, p) ->
        db.bookmarkDao().insert(BookmarkEntity(bookUri = uri, chapterIndex = c, paragraphIndex = p, createdAt = 100L + i))
    }

    private suspend fun word(chapter: Int, paragraph: Int) = db.savedWordDao().insert(
        SavedWordEntity(
            word = "w", sourceLang = "en", targetLang = "ru", translation = "t", bookUri = uri, bookTitle = "T",
            chapterIndex = chapter, paragraphIndex = paragraph, contextSnippet = "",
        )
    )

    private suspend fun note(chapter: Int, paragraph: Int, updatedAt: Long = 1L, body: String = "$chapter-$paragraph") =
        db.noteDao().upsert(NoteEntity(uri, chapter, paragraph, body, createdAt = 1L, updatedAt = updatedAt))

    /** The stored rows, also those still in the old numbers. */
    private fun bookmarks(uri: String = this.uri): List<Triple<Long, Int, Int>> = db.openHelper.readableDatabase
        .query("SELECT id, chapterIndex, paragraphIndex FROM bookmarks WHERE bookUri = ? ORDER BY id", arrayOf<Any?>(uri))
        .use { c -> buildList { while (c.moveToNext()) add(Triple(c.getLong(0), c.getInt(1), c.getInt(2))) } }

    private fun rows(sql: String): List<String> = db.openHelper.readableDatabase.query(sql).use { c ->
        buildList { while (c.moveToNext()) add((0 until c.columnCount).joinToString(",") { c.getString(it) ?: "null" }) }
    }

    private suspend fun layout(uri: String = this.uri) = db.bookDao().layoutVersionOf(uri)
    private fun placeIsMarked(uri: String = this.uri) = prefs.contains("place_layout_$uri")

    /** The place on "x" and bookmarks on "moved" and "y": see [renumberedBook]. */
    private suspend fun readInVersion32(uri: String = this.uri) {
        oldPlace(1, 3, 40, uri = uri)
        oldBookmarks(1 to 1, 1 to 4, uri = uri)
    }

    private val placeNow = ReadingPosition(2, 1, 40)
    private val bookmarksNow = listOf(Triple(1L, 2, 2), Triple(2L, 2, 3))

    private suspend fun assertCarriedOver(uri: String = this.uri) {
        assertEquals(placeNow, places.getReadingPosition(uri))
        assertEquals(5f / 11, places.getProgress(uri)!!, 0.0001f)
        assertTrue(placeIsMarked(uri))
        assertEquals(bookmarksNow, bookmarks(uri))
        assertEquals(BookLayout.TODAY, layout(uri))
    }

    // ── Once ─────────────────────────────────────────────────────────────────────────────────

    @Test
    fun `everything saved in a book is carried over at its first open and never again`() = runTest {
        oldRow(); readInVersion32(); word(1, 4); note(0, 1)
        places.saveExcerpt(uri, "x"); places.markFinished(uri)
        oldRow("/b/other"); oldBookmarks(1 to 1, uri = "/b/other")

        repeat(2) {
            assertTrue(open().marks)
            assertCarriedOver()
            assertEquals(listOf("2,3"), rows("SELECT chapterIndex, paragraphIndex FROM saved_words"))
            assertEquals(listOf("1,2,0-1"), rows("SELECT chapterIndex, paragraphIndex, body FROM notes"))
            assertEquals("x", places.getExcerpt(uri))
            assertTrue(places.isFinished(uri))
            restart()
        }

        assertEquals("another book is left alone", listOf(Triple(3L, 1, 1)), bookmarks("/b/other"))
        assertEquals(BookLayout.V32, layout("/b/other"))
        assertEquals(0, crash.recorded.size)
    }

    @Test
    fun `two opens at once carry over once`() = runTest {
        oldRow(); readInVersion32()
        val running = AtomicInteger()
        val most = AtomicInteger()
        val slow = object : BookLibraryRepository by library {
            override suspend fun carryMarksOver(uri: String, convert: (Int, Int) -> CarriedMark) {
                most.accumulateAndGet(running.incrementAndGet(), ::maxOf)
                kotlinx.coroutines.delay(20)
                library.carryMarksOver(uri, convert)
                running.decrementAndGet()
            }
        }
        val carry = CarryPlacesOverUseCase(places, slow, crash, Dispatchers.IO)

        List(8) { async(Dispatchers.Default) { carry(book) } }.awaitAll()

        assertCarriedOver()
        assertEquals("one after the other", 1, most.get())
    }

    @Test
    fun `a book that is numbered as it was is only marked`() = runTest {
        val same = book.copy(earlier = EarlierLayout.unchanged(book.chapters))
        oldRow(); oldPlace(2, 4, 40, progress = null); oldBookmarks(2 to 1, 2 to 4)

        open(same)

        assertEquals(ReadingPosition(2, 4, 40), places.getReadingPosition(uri))
        assertNull("a share that was never saved is not made up", places.getProgress(uri))
        assertEquals(listOf(Triple(1L, 2, 1), Triple(2L, 2, 4)), bookmarks())
        assertTrue(placeIsMarked())
        assertEquals(BookLayout.TODAY, layout())
    }

    // ── A kill or a failure between the two stores ───────────────────────────────────────────

    private inner class NoMarks(private val failure: Throwable) : BookLibraryRepository by library {
        override suspend fun carryMarksOver(uri: String, convert: (Int, Int) -> CarriedMark) = throw failure
    }

    @Test
    fun `killed after the place and before the bookmarks, the next open does the bookmarks alone`() = runTest {
        oldRow(); readInVersion32()
        places.carryPlaceOver(uri) { CarriedPlace(placeNow, 5f / 11) }
        restart()
        assertEquals(BookLayout.V32, layout())

        open()

        assertCarriedOver()
    }

    @Test
    fun `killed after the bookmarks and before the place, the next open does the place alone`() = runTest {
        oldRow(); readInVersion32()
        library.carryMarksOver(uri, book::carriedMark)
        restart()
        assertFalse(placeIsMarked())
        assertEquals(bookmarksNow, bookmarks())

        open()

        assertCarriedOver()
    }

    @Test
    fun `when the bookmarks fail the place is carried over, and they are at the next open`() = runTest {
        oldRow(); readInVersion32()

        assertFalse(open(library = NoMarks(IOException("disk full"))).marks)
        assertEquals(placeNow, places.getReadingPosition(uri))
        assertEquals(listOf("The bookmarks of a book were not carried over"), crash.recorded.map { it.second })

        restart()
        assertTrue(open().marks)
        assertCarriedOver()
    }

    @Test
    fun `when the place fails the bookmarks are carried over, and it is at the next open`() = runTest {
        oldRow(); readInVersion32()

        assertEquals(CarriedOver(place = true, marks = true), open(preferences = ReadingProgressManager(FullDisk(context))))
        assertEquals(listOf("The place in a book was not carried over"), crash.recorded.map { it.second })
        assertCarriedOver() // the place in memory only

        prefs.edit().clear().commit()
        oldPlace(1, 3, 40) // what the disk still has
        restart()
        assertEquals(CarriedOver(place = true, marks = true), open())
        assertCarriedOver()
        assertEquals("the place is not carried over twice", CarriedOver(place = false, marks = true), open())
    }

    // ── A book whose old paragraphs cannot be found ──────────────────────────────────────────

    /** Trying again would find no more, and the reader would save the old number as one of today's. */
    @Test
    fun `a place whose paragraph cannot be found goes to its chapter's start, for good`() = runTest {
        oldRow(); readInVersion32()
        val disk = FullDisk(context) // only to see the commits

        assertTrue(open(book.lostIn(1), preferences = ReadingProgressManager(disk)).place)

        assertEquals("one write", 1, disk.commits.size)
        assertTrue(disk.commits.single().containsAll(listOf("place_layout_$uri", "last_paragraph_$uri", "progress_$uri")))
        restart()
        open()
        assertEquals(ReadingPosition(1, 0, 0), places.getReadingPosition(uri))
        assertEquals(1f / 11, places.getProgress(uri)!!, 0.0001f)
    }

    @Test
    fun `a chapter that is not there any more is the last one when its place cannot be found`() = runTest {
        oldPlace(3, 1, 40)

        open(book.copy(chapters = book.chapters.take(2)).lostIn(3))

        assertEquals(ReadingPosition(1, 0, 0), places.getReadingPosition(uri))
        assertEquals(listOf("The paragraph of a saved place was not found"), crash.recorded.map { it.second })
    }

    @Test
    fun `marks whose paragraph cannot be found keep their numbers and the rest is carried over`() = runTest {
        oldRow()
        oldBookmarks(1 to 1, 1 to 5, 0 to 0, 1 to 2) // today's chapter 1 has three paragraphs
        note(1, 5); note(0, 0); word(1, 5); word(0, 0)

        assertEquals(CarriedOver(place = false, marks = true), open(book.lostIn(1)))

        assertEquals(
            "(1, 5) at the nearest there is, and none taken for another",
            listOf(Triple(1L, 1, 1), Triple(2L, 1, 2), Triple(3L, 1, 1), Triple(4L, 1, 2)), bookmarks(),
        )
        assertEquals(listOf("1,1,0-0", "1,2,1-5"), rows("SELECT chapterIndex, paragraphIndex, body FROM notes ORDER BY 1, 2"))
        assertEquals(listOf("1,2", "1,1"), rows("SELECT chapterIndex, paragraphIndex FROM saved_words ORDER BY id"))
        assertEquals(BookLayout.TODAY, layout())
        assertEquals("one report for the book", listOf("The paragraph of a bookmark, note or word was not found"), crash.recorded.map { it.second })
    }

    @Test
    fun `a failure in the middle of the bookmarks, notes and words undoes them all`() = runTest {
        oldRow(); readInVersion32(); note(0, 0); word(1, 4)
        db.openHelper.writableDatabase.execSQL(
            "CREATE TRIGGER fail BEFORE UPDATE ON saved_words BEGIN SELECT RAISE(ABORT, 'disk full'); END"
        )

        assertFalse(open().marks)
        assertEquals(listOf(Triple(1L, 1, 1), Triple(2L, 1, 4)), bookmarks())
        assertEquals(listOf("0,0"), rows("SELECT chapterIndex, paragraphIndex FROM notes"))
        assertEquals(BookLayout.V32, layout())

        db.openHelper.writableDatabase.execSQL("DROP TRIGGER fail")
        assertTrue(open().marks)
        assertCarriedOver()
        assertEquals(listOf("1,1"), rows("SELECT chapterIndex, paragraphIndex FROM notes"))
        assertEquals(listOf("2,3"), rows("SELECT chapterIndex, paragraphIndex FROM saved_words"))
    }

    /** Preferences that cannot be written to disk: `commit()` says so and keeps them in memory only. */
    private class FullDisk(context: Context) : ContextWrapper(context) {
        /** The keys of every commit. */
        val commits = mutableListOf<Set<String>>()
        override fun getSharedPreferences(name: String, mode: Int): SharedPreferences {
            val real = super.getSharedPreferences(name, mode)
            return object : SharedPreferences by real {
                override fun edit(): SharedPreferences.Editor {
                    val editor = real.edit()
                    // The editor's own methods return the real one: this must be asked for commit() itself.
                    val keys = mutableSetOf<String>()
                    return object : SharedPreferences.Editor by editor {
                        override fun putInt(key: String, value: Int) = apply { editor.putInt(key, value); keys += key }
                        override fun putFloat(key: String, value: Float) = apply { editor.putFloat(key, value); keys += key }
                        override fun commit(): Boolean { editor.commit(); commits += keys; return false }
                    }
                }
            }
        }
    }

    @Test
    fun `a place that did not reach the disk is reported, and holds while the app runs`() = runTest {
        oldRow(); readInVersion32()

        val disk = FullDisk(context)
        assertTrue(open(preferences = ReadingProgressManager(disk)).marks)

        assertEquals(listOf("The place in a book was not carried over"), crash.recorded.map { it.second })
        assertCarriedOver()
        assertEquals(
            "the place and its mark are one write",
            listOf(setOf("place_layout_", "last_chapter_", "last_paragraph_", "last_paragraph_offset_", "progress_").map { it + uri }.toSet()),
            disk.commits,
        )
    }

    // ── Bookmarks, notes and words among themselves ──────────────────────────────────────────

    @Test
    fun `bookmarks that come to one paragraph become the oldest, the others keep their ids`() = runTest {
        oldRow()
        // "y" twice, the second copy bookmarked first; a chain (3 -> 1 -> 2) that overlaps itself.
        oldBookmarks(1 to 5, 1 to 4, 1 to 3, 1 to 1, 0 to 0)

        open()

        assertEquals(listOf(Triple(1L, 2, 3), Triple(3L, 2, 1), Triple(4L, 2, 2), Triple(5L, 1, 1)), bookmarks())
    }

    @Test
    fun `bookmarks the old book had no paragraph for are not taken for one another`() = runTest {
        oldRow()
        oldBookmarks(3 to 1, 3 to 8, 7 to 0, 3 to 9) // its file was a longer book then

        open()

        assertEquals(listOf(Triple(1L, 4, 1), Triple(2L, 4, 1), Triple(3L, 4, 0), Triple(4L, 4, 1)), bookmarks())
    }

    @Test
    fun `a guess does not take the place of a bookmark that belongs there`() = runTest {
        oldRow()
        oldBookmarks(3 to 99, 3 to 1, 3 to 1) // the last two are one paragraph, the first only near it

        open()

        assertEquals(listOf(Triple(1L, 4, 1), Triple(2L, 4, 1)), bookmarks())
    }

    @Test
    fun `notes that take each other's places all arrive, and of two that meet the later stays`() = runTest {
        oldRow()
        for (p in 0..3) note(1, p)
        note(1, 4, updatedAt = 9L)
        note(1, 5, updatedAt = 5L)

        open()

        assertEquals(
            listOf("2,0,1-0", "2,1,1-3", "2,2,1-1", "2,3,1-4", "2,4,1-2"),
            rows("SELECT chapterIndex, paragraphIndex, body FROM notes ORDER BY 1, 2"),
        )
    }

    // ── Books without the one or the other ───────────────────────────────────────────────────

    @Test
    fun `a book new to the library is in today's numbers from the start`() = runTest {
        adding().add(book)
        assertEquals(BookLayout.TODAY, layout())
        oldBookmarks(2 to 1) // made in this version before the reader has asked for the carrying over

        open()

        assertEquals(listOf(Triple(1L, 2, 1)), bookmarks())
        assertEquals("only the mark", setOf("place_layout_$uri"), prefs.all.keys)
    }

    @Test
    fun `a place without a row is carried over, and the book added later has nothing to carry`() = runTest {
        oldPlace(1, 3, 40)
        assertTrue(open().marks)
        assertEquals(placeNow, places.getReadingPosition(uri))

        adding().add(book)
        oldBookmarks(2 to 1)
        open()

        assertEquals(placeNow, places.getReadingPosition(uri))
        assertEquals(listOf(Triple(1L, 2, 1)), bookmarks())
    }

    @Test
    fun `a new row beside an old place, and an old row without a place, each go by their own mark`() = runTest {
        oldPlace(1, 3, 40)
        adding().add(book)
        oldBookmarks(2 to 1)
        oldRow("/b/unplaced"); oldBookmarks(1 to 1, uri = "/b/unplaced")

        open()
        open(renumberedBook("/b/unplaced"))

        assertEquals(placeNow, places.getReadingPosition(uri))
        assertEquals(listOf(Triple(1L, 2, 1)), bookmarks())
        assertEquals(ReadingPosition.START, places.getReadingPosition("/b/unplaced"))
        assertEquals(listOf(Triple(2L, 2, 2)), bookmarks("/b/unplaced"))
    }

    @Test
    fun `a place written in this version is not taken for an old one`() = runTest {
        oldPlace(1, 3, 40)
        places.saveReadingPosition(uri, ReadingPosition(2, 4, 3)) // while the carrying over was failing

        open()

        assertEquals(ReadingPosition(2, 4, 3), places.getReadingPosition(uri))
    }

    @Test
    fun `a reader who comes from before version 6 is at the start of the chapter they were in`() = runTest {
        prefs.edit().putInt("last_chapter_$uri", 1).putInt("last_scroll_${uri}_1", 6).putInt("last_scroll_offset_${uri}_1", 40).commit()

        open()

        assertEquals(ReadingPosition(2, 0, 0), places.getReadingPosition(uri))
    }

    // ── Saving a book again, and Removed books ───────────────────────────────────────────────

    @Test
    fun `saving a book again changes neither its bookmarks' numbers nor their mark`() = runTest {
        oldRow(); readInVersion32()
        adding().add(book)
        assertEquals("not carried over yet", BookLayout.V32, layout())

        open()
        adding().add(book)
        assertEquals(BookLayout.TODAY, layout())
        open()

        assertCarriedOver()
    }

    @Test
    fun `a book removed before the update and added again is carried over once`() = runTest {
        oldRow(removedAt = 5L); readInVersion32()

        repeat(2) {
            adding().add(book)
            open()
            assertCarriedOver()
            restart()
        }
    }

    @Test
    fun `a book removed and added again after it was carried over is left as it is`() = runTest {
        oldRow(); readInVersion32()
        open()
        DeleteBookUseCase(library, places, FakeBookFiles()).delete(uri, alsoReadingData = false)
        assertEquals(BookLayout.TODAY, layout())

        adding().add(book)
        open()

        assertCarriedOver()
    }

    @Test
    fun `a book deleted with its reading data starts anew`() = runTest {
        oldRow(); readInVersion32()
        DeleteBookUseCase(library, places, FakeBookFiles()).delete(uri, alsoReadingData = true)
        assertFalse(placeIsMarked())

        adding().add(book)
        open()

        assertEquals(ReadingPosition.START, places.getReadingPosition(uri))
        assertEquals(BookLayout.TODAY, layout())
    }

    // ── The Same book, from another folder ───────────────────────────────────────────────────

    private val otherBook = renumberedBook(otherUri)

    /** One file under two uris; the library has it under [uri]. */
    private suspend fun sameFile(removedAt: Long? = null) {
        keys.keys[uri] = "key"
        keys.keys[otherUri] = "key"
        oldRow(removedAt = removedAt, contentKey = "key")
        readInVersion32()
    }

    private suspend fun assertMovedAndCarriedOver() {
        assertCarriedOver(otherUri)
        assertNull("one row", layout(uri))
        assertFalse(places.getReadingPosition(uri) != ReadingPosition.START || placeIsMarked(uri))
    }

    @Test
    fun `the Same book added before its first open in this version is carried over under its new uri`() = runTest {
        sameFile()
        adding().add(otherBook)
        assertEquals("moved as it was", BookLayout.V32, layout(otherUri))
        assertFalse(placeIsMarked(otherUri))

        repeat(2) {
            open(otherBook)
            assertMovedAndCarriedOver()
            restart()
        }
    }

    @Test
    fun `the Same book added after its first open is not carried over again`() = runTest {
        sameFile()
        open()

        adding().add(otherBook)
        assertMovedAndCarriedOver()
        open(otherBook)

        assertMovedAndCarriedOver()
    }

    @Test
    fun `the Same book moves with one store carried over and the other not`() = runTest {
        sameFile()
        open(library = NoMarks(IOException()))
        adding().add(otherBook)
        assertEquals(BookLayout.V32, layout(otherUri))
        assertTrue(placeIsMarked(otherUri))
        open(otherBook)
        assertMovedAndCarriedOver()
    }

    @Test
    fun `the Same book moves with the bookmarks carried over and the place not`() = runTest {
        sameFile()
        library.carryMarksOver(uri, book::carriedMark)
        adding().add(otherBook)
        assertEquals(BookLayout.TODAY, layout(otherUri))
        assertFalse(placeIsMarked(otherUri))
        open(otherBook)
        assertMovedAndCarriedOver()
    }

    @Test
    fun `a removed Same book from another folder is carried over once`() = runTest {
        sameFile(removedAt = 5L)
        adding().add(otherBook)

        repeat(2) {
            open(otherBook)
            assertMovedAndCarriedOver()
        }
    }

    /** What is left under a uri from an earlier book there goes, its mark too. */
    @Test
    fun `an old place that moves to a uri with a mark of its own is still an old one`() = runTest {
        sameFile()
        places.saveReadingPosition(otherUri, ReadingPosition(4, 1, 0))

        adding().add(otherBook)
        assertFalse(placeIsMarked(otherUri))
        open(otherBook)

        assertMovedAndCarriedOver()
    }

    @Test
    fun `killed between copying the place and moving the book, both ways to go on carry over once`() = runTest {
        sameFile()
        places.copyBook(uri, otherUri)
        restart()

        open() // still under the old uri
        assertCarriedOver()
        adding().add(otherBook) // and then from the other folder after all
        open(otherBook)

        assertMovedAndCarriedOver()
    }

    @Test
    fun `a book whose file has become another one stays where it was, and the file is a new book`() = runTest {
        sameFile()
        keys.keys[uri] = "another file"
        adding().add(otherBook)
        assertEquals(BookLayout.TODAY, layout(otherUri))
        assertEquals(BookLayout.V32, layout())

        open(otherBook)
        assertEquals(emptyList<Any>(), bookmarks(otherUri))
        assertEquals(ReadingPosition.START, places.getReadingPosition(otherUri))
        open()
        assertCarriedOver()
    }

    // ── What others see meanwhile ────────────────────────────────────────────────────────────

    @Test
    fun `whoever watches the bookmarks and notes sees none in the old numbers, then all in today's`() = runTest {
        oldRow(); readInVersion32(); note(1, 1)
        val seen = Collections.synchronizedList(mutableListOf<List<Pair<Int, Int>>>())
        val watcher = launch(Dispatchers.Default) {
            BookmarkRepositoryImpl(db.bookmarkDao()).observeForBook(uri).collect { list -> seen += list.map { it.chapterIndex to it.paragraphIndex } }
        }
        waitUntil { seen.isNotEmpty() }
        assertEquals(emptyList<Any>(), NoteRepositoryImpl(db.noteDao()).observeForBook(uri).first())

        open()
        waitUntil { seen.last().isNotEmpty() }
        watcher.cancel()

        assertEquals(listOf(emptyList(), listOf(2 to 2, 2 to 3)), seen.distinct())
        assertEquals(1, NoteRepositoryImpl(db.noteDao()).observeForBook(uri).first().size)
    }

    /** The Library reads the place when the books table changes, and only then. */
    @Test
    fun `the Library is told after the place has been carried over`() = runTest {
        oldRow(); readInVersion32()
        val seen = Collections.synchronizedList(mutableListOf<Pair<ReadingPosition, Float?>>())
        val watcher = launch(Dispatchers.Default) {
            library.getAllBooks().collect { seen += places.getReadingPosition(uri) to places.getProgress(uri) }
        }
        waitUntil { seen.isNotEmpty() }

        // Slow, so that a change of the books table before it would be seen with the old place.
        open(preferences = object : ReadingPreferences by places {
            override fun carryPlaceOver(bookUri: String, convert: (ReadingPosition) -> CarriedPlace) {
                Thread.sleep(300)
                places.carryPlaceOver(bookUri, convert)
            }
        })
        waitUntil { seen.size > 1 }
        watcher.cancel()

        assertEquals(listOf(ReadingPosition(1, 3, 40) to 0.5f, placeNow to 5f / 11), seen.distinct())
    }

    private suspend fun waitUntil(condition: () -> Boolean) = kotlinx.coroutines.withContext(Dispatchers.Default) {
        withTimeout(10_000) { while (!condition()) kotlinx.coroutines.delay(10) }
    }
}

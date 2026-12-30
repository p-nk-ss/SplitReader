package com.example.splitreader.data.local

import android.app.Application
import android.content.Context
import androidx.test.core.app.ApplicationProvider
import com.example.splitreader.domain.model.CarriedPlace
import com.example.splitreader.domain.model.ReadingPosition
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import kotlin.concurrent.thread

/**
 * Real SharedPreferences under Robolectric: the plausible defects are key names (a position written
 * to one key and read from another; forgetting one book deleting another book's keys), which a fake
 * cannot observe. The keys of versions before 6 are seeded raw, exactly as those wrote them: nothing
 * reads them any more, but they go with their book.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class ReadingProgressManagerReadingPositionTest {

    private lateinit var prefs: android.content.SharedPreferences
    private lateinit var manager: ReadingProgressManager

    @Before
    fun setUp() {
        val context = ApplicationProvider.getApplicationContext<Application>()
        prefs = context.getSharedPreferences("reading_progress", Context.MODE_PRIVATE)
        prefs.edit().clear().commit()
        manager = ReadingProgressManager(context)
    }

    /** Up to chapter 9, which is all these tests have. */
    private fun legacyKeys(uri: String) =
        prefs.all.filterKeys { it.dropLast(1) in listOf("last_scroll_${uri}_", "last_scroll_offset_${uri}_") }

    private fun seedLegacy(uri: String, chapter: Int, item: Int, offset: Int) {
        prefs.edit()
            .putInt("last_chapter_$uri", chapter)
            .putInt("last_scroll_${uri}_$chapter", item)
            .putInt("last_scroll_offset_${uri}_$chapter", offset)
            .commit()
    }

    @Test
    fun `an unread book is at START`() {
        assertEquals(ReadingPosition.START, manager.getReadingPosition("/b/x"))
    }

    @Test
    fun `a Reading position round-trips per book`() {
        manager.saveReadingPosition("/b/x", ReadingPosition(3, 7, 42))
        manager.saveReadingPosition("/b/y", ReadingPosition(1, 2, 0))
        assertEquals(ReadingPosition(3, 7, 42), manager.getReadingPosition("/b/x"))
        assertEquals(ReadingPosition(1, 2, 0), manager.getReadingPosition("/b/y"))
    }

    @Test
    fun `a book last read before version 6 is at the start of its chapter`() {
        seedLegacy("/b/x", chapter = 4, item = 9, offset = 0)
        assertEquals(ReadingPosition(4, 0, 0), manager.getReadingPosition("/b/x"))
    }

    @Test
    fun `forgetting a book removes every key stored for it`() {
        seedLegacy("/b/x", chapter = 2, item = 5, offset = 30)
        manager.saveReadingPosition("/b/x", ReadingPosition(3, 7, 42))
        manager.saveProgress("/b/x", 0.25f)
        manager.saveExcerpt("/b/x", "excerpt")
        manager.markFinished("/b/x")
        manager.saveSourceLanguage("/b/x", com.example.splitreader.domain.model.Language.GERMAN)
        prefs.edit().putBoolean("position_v2_/b/x", true).commit() // written by versions 6 to 32

        prefs.edit().putString("last_book_uri", "/b/x").commit() // written by versions up to 27

        manager.forgetBook("/b/x")

        assertEquals(emptyList<String>(), prefs.all.filter { (k, v) -> "/b/x" in k || v == "/b/x" }.keys.sorted())
        assertEquals(ReadingPosition.START, manager.getReadingPosition("/b/x"))
        assertNull(manager.getProgress("/b/x"))
        assertFalse(manager.isFinished("/b/x"))
    }

    @Test
    fun `forgetting a book leaves a book whose uri extends it untouched`() {
        for (uri in listOf("/b/a", "/b/a_1")) {
            seedLegacy(uri, chapter = 1, item = 6, offset = 8)
            manager.saveProgress(uri, 0.5f)
            manager.markFinished(uri)
        }

        manager.forgetBook("/b/a")

        assertEquals(emptyMap<String, Any?>(), legacyKeys("/b/a"))
        assertEquals(mapOf("last_scroll_/b/a_1_1" to 6, "last_scroll_offset_/b/a_1_1" to 8), legacyKeys("/b/a_1"))
        assertEquals(0.5f, manager.getProgress("/b/a_1")!!, 0f)
        assertTrue(manager.isFinished("/b/a_1"))
    }

    @Test
    fun `progress is null until saved and round-trips`() {
        assertNull(manager.getProgress("/b/x"))
        manager.saveProgress("/b/x", 0.25f)
        assertEquals(0.25f, manager.getProgress("/b/x")!!, 0f)
    }

    @Test
    fun `copying a book carries every per-book key to the new uri and leaves the old ones as they were`() {
        seedLegacy("/b/x", chapter = 3, item = 6, offset = 8)
        prefs.edit().putBoolean("position_v2_/b/x", true).commit()
        manager.saveReadingPosition("/b/x", ReadingPosition(3, 7, 42))
        manager.saveProgress("/b/x", 0.5f)
        manager.saveExcerpt("/b/x", "Call me Ishmael")
        manager.markFinished("/b/x")
        manager.saveSourceLanguage("/b/x", com.example.splitreader.domain.model.Language.GERMAN)
        manager.saveProgress("/b/y", 0.9f) // the new uri's own stale value is replaced
        manager.saveProgress("/b/x_1", 0.1f) // a uri that extends the old one is not touched

        val before = prefs.all.filterKeys { "/b/x" in it && "/b/x_1" !in it }

        manager.copyBook("/b/x", "/b/y")

        assertEquals("the old uri keeps everything until forgetBook", before, prefs.all.filterKeys { "/b/x" in it && "/b/x_1" !in it })
        assertEquals(ReadingPosition(3, 7, 42), manager.getReadingPosition("/b/y"))
        assertEquals(0.5f, manager.getProgress("/b/y")!!, 0f)
        assertEquals("Call me Ishmael", manager.getExcerpt("/b/y"))
        assertTrue(manager.isFinished("/b/y"))
        assertEquals(com.example.splitreader.domain.model.Language.GERMAN, manager.getSourceLanguage("/b/y"))
        assertTrue(prefs.getBoolean("position_v2_/b/y", false))
        assertEquals(mapOf("last_scroll_/b/y_3" to 6, "last_scroll_offset_/b/y_3" to 8), legacyKeys("/b/y"))
        assertEquals(0.1f, manager.getProgress("/b/x_1")!!, 0f)
    }

    @Test
    fun `a place written says it is in today's numbers, and the mark goes where the place goes`() {
        manager.saveReadingPosition("/b/x", ReadingPosition(3, 7, 42))
        assertEquals(1, prefs.getInt("place_layout_/b/x", 0))

        manager.copyBook("/b/x", "/b/y")
        manager.forgetBook("/b/x")

        assertEquals(1, prefs.getInt("place_layout_/b/y", 0))
        assertFalse(prefs.contains("place_layout_/b/x"))
        manager.carryPlaceOver("/b/y") { error("it is not an old place") }
    }

    @Test
    fun `a place saved while the old one is being carried over is the one that stays`() {
        prefs.edit().putInt("last_chapter_/b/x", 1).commit()
        var saving: Thread? = null

        manager.carryPlaceOver("/b/x") {
            saving = thread { manager.saveReadingPosition("/b/x", ReadingPosition(3, 7, 42)) }.apply { join(300) }
            CarriedPlace(ReadingPosition(2, 0, 0), 0.5f)
        }
        saving!!.join()

        assertEquals(ReadingPosition(3, 7, 42), manager.getReadingPosition("/b/x"))
    }

    @Test
    fun `copying a book clears what the new uri had that the old one did not`() {
        manager.markFinished("/b/y")
        manager.saveProgress("/b/x", 0.2f)

        manager.copyBook("/b/x", "/b/y")

        assertFalse(manager.isFinished("/b/y"))
        assertEquals(0.2f, manager.getProgress("/b/y")!!, 0f)
    }
}

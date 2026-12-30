package com.example.splitreader.data.local

import android.app.Application
import android.content.Context
import android.database.sqlite.SQLiteDatabase
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.test.runTest
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.io.File

/**
 * v6 -> v7 adds `books.layoutVersion`: in whose numbers the book's bookmarks, notes and saved words
 * are. Every row from before it is in the numbers of versionCode 32 -- in the library or removed -- so
 * that it is carried over when the book is next opened. Room validates the migrated tables against
 * the entities on open, so a migration that drifts from [BookEntity] fails here too.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class Migration6To7Test {

    private val context: Context = ApplicationProvider.getApplicationContext()
    private val name = "migration-6-7.db"

    @After
    fun cleanup() { context.getDatabasePath(name).delete() }

    /** Creates the database exactly as Room 6 did, from `app/schemas/.../6.json`. */
    private fun createV6() {
        val schema = JSONObject(File("schemas/${AppDatabase::class.java.name}/6.json").readText())
            .getJSONObject("database")
        val file = context.getDatabasePath(name)
        file.parentFile?.mkdirs()
        SQLiteDatabase.openOrCreateDatabase(file, null).use { raw ->
            val entities = schema.getJSONArray("entities")
            for (i in 0 until entities.length()) {
                val entity = entities.getJSONObject(i)
                val table = entity.getString("tableName")
                raw.execSQL(entity.getString("createSql").replace("\${TABLE_NAME}", table))
                val indices = entity.optJSONArray("indices") ?: continue
                for (j in 0 until indices.length()) {
                    raw.execSQL(indices.getJSONObject(j).getString("createSql").replace("\${TABLE_NAME}", table))
                }
            }
            val setup = schema.getJSONArray("setupQueries")
            for (i in 0 until setup.length()) raw.execSQL(setup.getString(i))
            raw.execSQL(
                "INSERT INTO books (uri, title, author, coverPath, lastOpenedAt, chapterCount, synopsis, removedAt, contentKey) " +
                    "VALUES ('content://book/1', 'War and Peace', 'Tolstoy', '/covers/1.jpg', 111, 42, 'long', NULL, 'key1'), " +
                    "('content://book/2', 'Anna Karenina', 'Tolstoy', NULL, 222, 8, NULL, 999, NULL)"
            )
            raw.execSQL(
                "INSERT INTO bookmarks (bookUri, chapterIndex, paragraphIndex, label, createdAt) " +
                    "VALUES ('content://book/1', 3, 5, 'ch3', 333)"
            )
            raw.version = 6
        }
    }

    @Test
    fun `a v6 library opens at v7 with everything kept and every book in the old numbers`() = runTest {
        createV6()

        val db = Room.databaseBuilder(context, AppDatabase::class.java, name)
            .addMigrations(*Migrations.ALL)
            .allowMainThreadQueries()
            .build()
        try {
            val sdb = db.openHelper.writableDatabase // migrates, then validates against the entities
            assertEquals(7, sdb.version)
            sdb.query("SELECT uri, title, removedAt, contentKey, layoutVersion FROM books ORDER BY uri").use { c ->
                assertTrue(c.moveToFirst())
                assertEquals("War and Peace", c.getString(1))
                assertTrue(c.isNull(2))
                assertEquals("key1", c.getString(3))
                assertEquals(0, c.getInt(4))
                assertTrue(c.moveToNext())
                assertEquals(999L, c.getLong(2))
                assertTrue(c.isNull(3))
                assertEquals("a removed book is carried over too, when it is added again", 0, c.getInt(4))
            }
            assertEquals(listOf("content://book/1"), db.bookDao().getAllBooks().first().map { it.uri })
            // The rows themselves: a migrated book is in the old numbers, and observeForBook hides its bookmarks.
            db.openHelper.readableDatabase.query("SELECT COUNT(*) FROM bookmarks WHERE bookUri = 'content://book/1'").use { c ->
                assertTrue(c.moveToFirst())
                assertEquals(1, c.getInt(0))
            }
        } finally {
            db.close()
        }
    }
}

package com.example.splitreader.data.repository

import android.app.Application
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import com.example.splitreader.data.local.AppDatabase
import com.example.splitreader.data.local.BookEntity
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.test.runTest
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** Real Room (in-memory) so the ordering is the production one. */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class BookmarkRepositoryListTest {

    private lateinit var db: AppDatabase
    private lateinit var repo: BookmarkRepositoryImpl

    @Before
    fun setUp() = runTest {
        db = Room.inMemoryDatabaseBuilder(ApplicationProvider.getApplicationContext(), AppDatabase::class.java)
            .allowMainThreadQueries()
            .build()
        repo = BookmarkRepositoryImpl(db.bookmarkDao())
        for (uri in listOf("/b/x", "/b/y")) {
            db.bookDao().upsert(BookEntity(uri = uri, title = uri, author = "A", coverPath = null, lastOpenedAt = 0L, chapterCount = 2, layoutVersion = 1))
        }
    }

    @After
    fun tearDown() = db.close()

    @Test
    fun `observeForBook orders by chapter then paragraph`() = runTest {
        repo.add("/b/x", 1, 0)
        repo.add("/b/x", 0, 7)
        repo.add("/b/x", 0, 2)
        assertEquals(listOf(0 to 2, 0 to 7, 1 to 0), repo.observeForBook("/b/x").first().map { it.chapterIndex to it.paragraphIndex })
    }
}

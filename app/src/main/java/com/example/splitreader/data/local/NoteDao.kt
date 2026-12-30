package com.example.splitreader.data.local

import androidx.room.Dao
import androidx.room.Delete
import androidx.room.Insert
import androidx.room.OnConflictStrategy
import androidx.room.Query
import com.example.splitreader.domain.model.BookLayout
import kotlinx.coroutines.flow.Flow

@Dao
interface NoteDao {
    /**
     * Empty while the book's notes are in the numbers of versionCode 32: in today's text those are
     * other paragraphs. They appear, in one step, with the transaction that carries them over.
     */
    @Query(
        "SELECT * FROM notes WHERE bookUri = :uri " +
            "AND EXISTS (SELECT 1 FROM books WHERE uri = :uri AND layoutVersion >= ${BookLayout.TODAY}) " +
            "ORDER BY chapterIndex, paragraphIndex"
    )
    fun observeForBook(uri: String): Flow<List<NoteEntity>>

    @Insert(onConflict = OnConflictStrategy.REPLACE)
    suspend fun upsert(n: NoteEntity)

    @Delete suspend fun delete(n: NoteEntity)
}

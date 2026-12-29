package com.example.splitreader.data.local

import androidx.room.Dao
import androidx.room.Insert
import androidx.room.OnConflictStrategy
import androidx.room.Query
import androidx.room.Transaction
import androidx.room.Upsert
import com.example.splitreader.domain.model.BookLayout
import com.example.splitreader.domain.model.CarriedMark
import kotlinx.coroutines.flow.Flow
import java.io.File

/**
 * A row with `removedAt` set is a deleted book kept only for its bookmarks and notes (see
 * [BookEntity.removedAt]). Every read here answers for the library, so every read excludes it;
 * a new query on this table must do the same -- except the Same book section at the end, which
 * exists to find removed books.
 */
@Dao
interface BookDao {
    @Query("SELECT * FROM books WHERE removedAt IS NULL ORDER BY lastOpenedAt DESC")
    fun getAllBooks(): Flow<List<BookEntity>>

    // Must update the existing row in place. Bookmarks/notes (CASCADE) and saved words/reading
    // sessions (SET NULL) reference books.uri, and INSERT OR REPLACE deletes the row first, which
    // fires those actions and wipes or orphans the reader's data on every re-import.
    // Upserting a removed book (removedAt = null in the new row) is what brings it back.
    // It writes every column, layoutVersion too: only saveKeepingCover knows what must be kept.
    @Upsert
    suspend fun upsert(book: BookEntity)

    /**
     * Saves [book], keeping the stored content key and layout; when it comes without a cover (a re-parse whose picture write failed) the cover
     * stored for the book in the library is kept -- while its file is there: a path to a file that
     * is gone would be a card without its cover until a parse writes one again. The read and the write are ONE transaction: as two
     * statements, a removal landing between them (it deletes the cover file) was undone by the write,
     * which brought the book back with the deleted file's path.
     */
    @Transaction
    suspend fun saveKeepingCover(book: BookEntity) {
        val cover = book.coverPath ?: coverPathOf(book.uri)?.takeIf { stored ->
            try { File(stored).isFile } catch (_: Exception) { false }
        }
        // The content key is the Same book's and the layout is the bookmarks', not the parse's: a save
        // never forgets the one and never touches the other, for a removed book that comes back too.
        val stored = anyRow(book.uri)
        upsert(
            book.copy(
                coverPath = cover,
                contentKey = book.contentKey ?: stored?.contentKey,
                layoutVersion = stored?.layoutVersion ?: book.layoutVersion,
            )
        )
    }

    // Not filtered: a touch changes nothing a library read can see on a removed row.
    @Query("UPDATE books SET lastOpenedAt = :timestamp WHERE uri = :uri")
    suspend fun updateLastOpenedAt(uri: String, timestamp: Long)

    /** Hides the book and keeps its row (and with it the book's bookmarks and notes). */
    @Query("UPDATE books SET removedAt = :timestamp WHERE uri = :uri AND removedAt IS NULL")
    suspend fun markRemoved(uri: String, timestamp: Long)

    /** Deletes the row -- removed or not -- and with it the book's bookmarks and notes. */
    @Query("DELETE FROM books WHERE uri = :uri")
    suspend fun deleteByUri(uri: String)

    // A removed book's cover file was deleted with its other files: its stored path is dead, and
    // the save that brings the book back must not inherit it.
    @Query("SELECT coverPath FROM books WHERE uri = :uri AND removedAt IS NULL")
    suspend fun coverPathOf(uri: String): String?

    @Query("SELECT COUNT(*) FROM books WHERE removedAt IS NULL")
    suspend fun count(): Int

    @Query("SELECT EXISTS(SELECT 1 FROM books WHERE uri = :uri AND removedAt IS NULL)")
    suspend fun exists(uri: String): Boolean

    // ── The Same book: these see removed rows too ────────────────────────────────────────────

    @Query("SELECT uri, contentKey, removedAt IS NOT NULL AS removed FROM books WHERE uri = :uri")
    suspend fun storedRow(uri: String): StoredBookRow?

    // A book in the library first: a file added twice before v29 has two rows with one key.
    @Query(
        "SELECT uri, contentKey, removedAt IS NOT NULL AS removed FROM books WHERE contentKey = :contentKey " +
            "ORDER BY removedAt IS NOT NULL, lastOpenedAt DESC LIMIT 1"
    )
    suspend fun rowWithContent(contentKey: String): StoredBookRow?

    @Query("UPDATE books SET contentKey = :contentKey WHERE uri = :uri")
    suspend fun setContentKey(uri: String, contentKey: String)

    @Query("SELECT * FROM books WHERE uri = :uri")
    suspend fun anyRow(uri: String): BookEntity?

    @Insert(onConflict = OnConflictStrategy.ABORT)
    suspend fun insertNew(book: BookEntity)

    @Query("UPDATE bookmarks SET bookUri = :to WHERE bookUri = :from")
    suspend fun repointBookmarks(from: String, to: String)

    @Query("UPDATE notes SET bookUri = :to WHERE bookUri = :from")
    suspend fun repointNotes(from: String, to: String)

    @Query("UPDATE saved_words SET bookUri = :to WHERE bookUri = :from")
    suspend fun repointSavedWords(from: String, to: String)

    @Query("UPDATE reading_sessions SET bookUri = :to WHERE bookUri = :from")
    suspend fun repointReadingSessions(from: String, to: String)

    /**
     * Moves the book at [from] to [to] (which must have no row) with everything that references it.
     * The foreign keys have no ON UPDATE action and are checked per statement, so the uri cannot be
     * updated in place: the new row goes in first, the children are repointed to it, and only then
     * is the old row -- by now without children -- deleted. One transaction: all of it or nothing.
     * The new row has no cover: the old one's file is named after [from] and goes with its files.
     */
    @Transaction
    suspend fun move(from: String, to: String) {
        val row = anyRow(from) ?: return
        insertNew(row.copy(uri = to, coverPath = null))
        repointBookmarks(from, to)
        repointNotes(from, to)
        repointSavedWords(from, to)
        repointReadingSessions(from, to)
        deleteByUri(from)
    }

    // ── Paragraph numbers ────────────────────────────────────────────────────────────────────

    @Query("SELECT layoutVersion FROM books WHERE uri = :uri")
    suspend fun layoutVersionOf(uri: String): Int?

    @Query("UPDATE books SET layoutVersion = :layoutVersion WHERE uri = :uri")
    suspend fun setLayoutVersion(uri: String, layoutVersion: Int)

    @Query("SELECT * FROM bookmarks WHERE bookUri = :uri ORDER BY createdAt, id")
    suspend fun bookmarksOldestFirst(uri: String): List<BookmarkEntity>

    @Query("UPDATE bookmarks SET chapterIndex = :chapter, paragraphIndex = :paragraph WHERE id = :id")
    suspend fun setBookmarkPlace(id: Long, chapter: Int, paragraph: Int)

    @Query("DELETE FROM bookmarks WHERE id = :id")
    suspend fun deleteBookmark(id: Long)

    @Query("SELECT * FROM notes WHERE bookUri = :uri ORDER BY updatedAt, chapterIndex, paragraphIndex")
    suspend fun notesLatestLast(uri: String): List<NoteEntity>

    @Query("DELETE FROM notes WHERE bookUri = :uri")
    suspend fun deleteNotes(uri: String)

    @Insert(onConflict = OnConflictStrategy.ABORT)
    suspend fun insertNotes(notes: List<NoteEntity>)

    @Query("SELECT * FROM saved_words WHERE bookUri = :uri")
    suspend fun savedWordsOf(uri: String): List<SavedWordEntity>

    @Query("UPDATE saved_words SET chapterIndex = :chapter, paragraphIndex = :paragraph WHERE id = :id")
    suspend fun setSavedWordPlace(id: Long, chapter: Int, paragraph: Int)

    /**
     * Carries the bookmarks, notes and saved words of [uri], removed or not, from the paragraph numbers
     * of versionCode 32 to today's, once: they and the mark (`layoutVersion`) are one transaction.
     */
    @Transaction
    suspend fun carryMarksOver(uri: String, convert: (Int, Int) -> CarriedMark) {
        val layout = layoutVersionOf(uri) ?: return // no row, so nothing that hangs off it
        if (layout >= BookLayout.TODAY) return

        val taken = HashSet<Pair<Int, Int>>()
        for (bookmark in bookmarksOldestFirst(uri)) {
            val now = convert(bookmark.chapterIndex, bookmark.paragraphIndex)
            when {
                // Only paragraphs that have become one take a bookmark away; a guess neither goes nor
                // makes another go.
                !now.isNearest && !taken.add(now.chapter to now.paragraph) -> deleteBookmark(bookmark.id)
                now.chapter != bookmark.chapterIndex || now.paragraph != bookmark.paragraphIndex ->
                    setBookmarkPlace(bookmark.id, now.chapter, now.paragraph)
            }
        }

        // A note's place is its key: moved one at a time, one would land on another that has yet to move.
        val notes = notesLatestLast(uri)
        val moved = notes.map { note ->
            val now = convert(note.chapterIndex, note.paragraphIndex)
            note.copy(chapterIndex = now.chapter, paragraphIndex = now.paragraph)
        }
        if (moved != notes) {
            deleteNotes(uri)
            insertNotes(moved.associateBy { it.chapterIndex to it.paragraphIndex }.values.toList())
        }

        for (word in savedWordsOf(uri)) {
            val now = convert(word.chapterIndex, word.paragraphIndex)
            if (now.chapter != word.chapterIndex || now.paragraph != word.paragraphIndex) {
                setSavedWordPlace(word.id, now.chapter, now.paragraph)
            }
        }
        setLayoutVersion(uri, BookLayout.TODAY)
    }
}

/** A books row as the Same book lookup reads it. */
data class StoredBookRow(val uri: String, val contentKey: String?, val removed: Boolean)

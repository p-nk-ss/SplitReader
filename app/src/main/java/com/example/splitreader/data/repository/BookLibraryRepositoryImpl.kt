package com.example.splitreader.data.repository

import com.example.splitreader.data.local.BookDao
import com.example.splitreader.data.local.BookEntity
import com.example.splitreader.data.local.StoredBookRow
import com.example.splitreader.data.repository.mapper.toDomain
import com.example.splitreader.domain.model.Book
import com.example.splitreader.domain.model.BookLayout
import com.example.splitreader.domain.model.CarriedMark
import com.example.splitreader.domain.model.LibraryBook
import com.example.splitreader.domain.model.StoredBook
import com.example.splitreader.domain.repository.BookLibraryRepository
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.map
import javax.inject.Inject
import javax.inject.Singleton

@Singleton
class BookLibraryRepositoryImpl @Inject constructor(
    private val bookDao: BookDao,
) : BookLibraryRepository {

    override fun getAllBooks(): Flow<List<LibraryBook>> =
        bookDao.getAllBooks().map { list -> list.map { it.toDomain() } }

    override suspend fun saveBook(book: Book) {
        bookDao.saveKeepingCover(
            BookEntity(
                uri = book.filePath,
                title = book.title,
                author = book.author,
                // None (a re-parse whose picture write failed): the DAO keeps the stored one.
                coverPath = book.coverPath,
                lastOpenedAt = System.currentTimeMillis(),
                chapterCount = book.chapters.size,
                synopsis = book.synopsis,
                // Saving is also how a removed book comes back: it is in the library again.
                removedAt = null,
                // Of a new row: it has no bookmarks yet, and the reader makes them in today's numbers.
                // The DAO keeps a stored one, whose bookmarks may still be in the old numbers.
                layoutVersion = BookLayout.TODAY,
            )
        )
    }

    override suspend fun touchBook(uri: String) =
        bookDao.updateLastOpenedAt(uri, System.currentTimeMillis())

    override suspend fun removeBook(uri: String) = bookDao.markRemoved(uri, System.currentTimeMillis())

    override suspend fun deleteBook(uri: String) = bookDao.deleteByUri(uri)

    override suspend fun bookCount(): Int = bookDao.count()

    override suspend fun exists(uri: String): Boolean = bookDao.exists(uri)

    override suspend fun stored(uri: String): StoredBook? = bookDao.storedRow(uri)?.toDomain()

    override suspend fun withContent(contentKey: String): StoredBook? =
        bookDao.rowWithContent(contentKey)?.toDomain()

    override suspend fun setContentKey(uri: String, contentKey: String) = bookDao.setContentKey(uri, contentKey)

    override suspend fun moveBook(from: String, to: String) = bookDao.move(from, to)

    override suspend fun carryMarksOver(uri: String, convert: (chapter: Int, paragraph: Int) -> CarriedMark) =
        bookDao.carryMarksOver(uri, convert)

    private fun StoredBookRow.toDomain() = StoredBook(uri = uri, contentKey = contentKey, removed = removed)
}

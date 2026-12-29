package com.example.splitreader.domain.usecase

import com.example.splitreader.domain.CrashReporter
import com.example.splitreader.domain.IoDispatcher
import com.example.splitreader.domain.model.Book
import com.example.splitreader.domain.model.carriedMark
import com.example.splitreader.domain.model.carriedPlace
import com.example.splitreader.domain.repository.BookLibraryRepository
import com.example.splitreader.domain.repository.ReadingPreferences
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import javax.inject.Inject
import javax.inject.Singleton

/**
 * Carries what a reader saved in a book under versionCode 32 over to today's paragraph numbers, once
 * per book, when it is first opened in this version (docs/adr/0003). Call it before the place or the
 * bookmarks are read, and again before a bookmark or a word is written if it said false.
 *
 * The place is in SharedPreferences and the bookmarks, notes and saved words are in Room, and nothing
 * can write both at once. So each says for itself in whose numbers it is, in the same write as the
 * numbers, and each is carried over whether or not the other was: after a process death or a failure at
 * any point the next open does what is left and nothing twice.
 *
 * The place goes first: the Library redraws its cards when the books table changes, and reads the
 * place and the progress then.
 */
@Singleton
class CarryPlacesOverUseCase @Inject constructor(
    private val preferences: ReadingPreferences,
    private val library: BookLibraryRepository,
    private val crashReporter: CrashReporter,
    @IoDispatcher private val io: CoroutineDispatcher,
) {
    private val mutex = Mutex()

    /**
     * Never fails: what goes wrong is reported and the book opens. Returns whether the book's
     * bookmarks, notes and words are in today's numbers now, so that more may be written beside them.
     */
    suspend operator fun invoke(book: Book): Boolean = mutex.withLock {
        withContext(io) {
            attempt("The place in a book was not carried over") {
                preferences.carryPlaceOver(book.filePath, book::carriedPlace)
            }
            attempt("The bookmarks of a book were not carried over") {
                library.carryMarksOver(book.filePath, book::carriedMark)
            }
        }
    }

    private suspend fun attempt(failure: String, step: suspend () -> Unit): Boolean = try {
        step()
        true
    } catch (e: CancellationException) {
        throw e
    } catch (e: Exception) {
        crashReporter.recordNonFatal(e, failure)
        false
    }
}

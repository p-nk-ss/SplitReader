package com.example.splitreader.domain.usecase

import com.example.splitreader.domain.CrashReporter
import com.example.splitreader.domain.IoDispatcher
import com.example.splitreader.domain.model.Book
import com.example.splitreader.domain.model.CarriedMark
import com.example.splitreader.domain.model.carriedMark
import com.example.splitreader.domain.model.carriedPlace
import com.example.splitreader.domain.model.chapterStart
import com.example.splitreader.domain.model.sameNumber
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
 * bookmarks are read, and again before a bookmark or a word is written if [CarriedOver.marks] is false.
 *
 * The place is in SharedPreferences and the bookmarks, notes and saved words are in Room, and nothing
 * can write both at once. So each says for itself in whose numbers it is, in the same write as the
 * numbers, and each is carried over whether or not the other was: after a process death or a failure at
 * any point the next open does what is left and nothing twice.
 *
 * A write that fails is tried again. A paragraph whose place now cannot be worked out is not: the next
 * parse would say the same, and the reader would meanwhile save an old number as one of today's. The
 * place then goes to the start of its chapter, a mark keeps its number, and both count as carried over.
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
     * Never fails: what goes wrong is reported and the book opens.
     */
    suspend operator fun invoke(book: Book): CarriedOver = mutex.withLock {
        withContext(io) {
            var place = false
            attempt("The place in a book was not carried over") {
                val today = orElse("The paragraph of a saved place was not found", book::carriedPlace, book::chapterStart)
                preferences.carryPlaceOver(book.filePath) { then -> today(then).also { place = true } }
            }
            val marks = attempt("The bookmarks of a book were not carried over") {
                val today = orElse<Pair<Int, Int>, CarriedMark>(
                    "The paragraph of a bookmark, note or word was not found",
                    { (chapter, paragraph) -> book.carriedMark(chapter, paragraph) },
                    { (chapter, paragraph) -> book.sameNumber(chapter, paragraph) },
                )
                library.carryMarksOver(book.filePath) { chapter, paragraph -> today(chapter to paragraph) }
            }
            CarriedOver(place, marks)
        }
    }

    /** [convert], with [fallback] for what it fails on; only the first failure is reported. */
    private fun <A, B> orElse(failure: String, convert: (A) -> B, fallback: (A) -> B): (A) -> B {
        var isReported = false
        return { then ->
            try {
                convert(then)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                if (!isReported) crashReporter.recordNonFatal(e, failure)
                isReported = true
                fallback(then)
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

/** What one call of [CarryPlacesOverUseCase] found and did. */
data class CarriedOver(
    /** The book had a place in the numbers of versionCode 32 and this call moved it. */
    val place: Boolean,
    /** The book's bookmarks, notes and words are in today's numbers now, so more may be written beside them. */
    val marks: Boolean,
)

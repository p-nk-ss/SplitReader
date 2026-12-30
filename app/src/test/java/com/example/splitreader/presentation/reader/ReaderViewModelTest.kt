package com.example.splitreader.presentation.reader

import android.app.Application
import com.example.splitreader.domain.model.Book
import com.example.splitreader.domain.model.BookLayout
import com.example.splitreader.domain.model.Chapter
import com.example.splitreader.domain.model.EarlierChapter
import com.example.splitreader.domain.model.EarlierLayout
import com.example.splitreader.domain.model.EarlierParagraphs
import com.example.splitreader.domain.model.Language
import com.example.splitreader.domain.model.ReadingPosition
import com.example.splitreader.domain.model.Resolution
import com.example.splitreader.domain.model.TranslationProvider
import com.example.splitreader.domain.model.TranslationState
import com.example.splitreader.fakes.FakeBookLibraryRepository
import com.example.splitreader.fakes.FakeReadingPreferences
import com.example.splitreader.fakes.FakeTranslationRepository
import com.example.splitreader.fakes.FakeTranslatorSettings
import com.example.splitreader.fakes.lostIn
import java.io.IOException
import java.util.Collections
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceUntilIdle
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

/** Chapter c has `sizes[c]` paragraphs named "c<c>p<i>". */
private fun book(vararg sizes: Int) = Book(
    title = "T", author = "A", filePath = "/b",
    chapters = sizes.mapIndexed { c, n -> Chapter(index = c, title = "C$c", paragraphs = List(n) { "c${c}p$it" }) },
)

/**
 * A real ReaderViewModel over fakes: the wiring between the VM's user actions and the translation
 * engine, the reading position and what was saved under versionCode 32. The engine runs on viewModelScope, which
 * the rule puts on the test dispatcher, so `advanceUntilIdle()` drives it to completion.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class ReaderViewModelTest {

    @get:Rule val main = MainDispatcherRule()

    private fun harness(
        book: Book,
        prefs: FakeReadingPreferences = FakeReadingPreferences(),
        repo: FakeTranslationRepository = FakeTranslationRepository(),
        library: FakeBookLibraryRepository = FakeBookLibraryRepository(),
        settings: FakeTranslatorSettings = FakeTranslatorSettings(current = TranslationProvider.QUICK_TRANSLATE),
    ) = ReaderViewModelHarness(
        book, prefs = prefs, repo = repo, library = library, settings = settings, ioDispatcher = main.dispatcher,
    )

    /** Subscribes to uiState (it is WhileSubscribed), opens the book and waits for it. */
    private suspend fun TestScope.open(h: ReaderViewModelHarness): ReaderUiState.Success {
        backgroundScope.launch { h.vm.uiState.collect {} }
        h.vm.loadBook(h.uri)
        return awaitLoaded(h)
    }

    private fun ReaderViewModelHarness.success() = vm.uiState.value as ReaderUiState.Success

    private fun ReaderViewModelHarness.text(chapter: Int, paragraph: Int) =
        success().chapterTranslations[chapter]?.getOrNull(paragraph)

    @Test
    fun `a language change retranslates every visible paragraph`() = runTest(main.dispatcher) {
        val h = harness(book(20))
        open(h)
        h.vm.onVisibleRange(0, 0, 0, 9)
        advanceUntilIdle()

        h.vm.setTargetLanguage(Language.GERMAN)
        advanceUntilIdle()

        for (i in 0..9) assertTrue("c0p$i in German", ("c0p$i" to Language.GERMAN) in h.repo.calls)
    }

    @Test
    fun `hiding the translation via updateAppearance stops a paid provider and showing it resumes`() = runTest(main.dispatcher) {
        val h = harness(book(20))
        open(h)
        advanceUntilIdle()

        h.vm.updateAppearance { it.copy(showTranslation = false) } // hide
        h.vm.onVisibleRange(0, 10, 0, 14)
        advanceUntilIdle()
        val hidden = (10..14).map { "c0p$it" }.filter { it in h.repo.texts() }
        assertTrue("translated while hidden: $hidden", hidden.isEmpty())
        assertFalse("the new visibility never reached uiState", h.success().appearance.showTranslation)

        h.vm.updateAppearance { it.copy(showTranslation = true) } // show
        advanceUntilIdle()
        for (i in 10..14) assertTrue("c0p$i after showing", "c0p$i" in h.repo.texts())
    }

    /**
     * Hide then show before the VM's `appearance` collector runs: the "was it visible?" check must
     * not read a `_state` that still says visible, or the second call looks like a no-op and the
     * engine stays stopped.
     */
    @Test
    fun `hide then show in one frame leaves the translation running`() = runTest(main.dispatcher) {
        val h = harness(book(20))
        open(h)
        advanceUntilIdle()

        h.vm.updateAppearance { it.copy(showTranslation = false) }
        h.vm.updateAppearance { it.copy(showTranslation = true) }
        h.vm.onVisibleRange(0, 10, 0, 14)
        advanceUntilIdle()

        for (i in 10..14) assertTrue("c0p$i after hide+show", "c0p$i" in h.repo.texts())
    }

    @Test
    fun `whole-chapter reaches the engine`() = runTest(main.dispatcher) {
        val h = harness(book(30))
        open(h)
        h.vm.onVisibleRange(0, 0, 0, 2)
        advanceUntilIdle()

        h.vm.translateWholeChapter()
        advanceUntilIdle()

        val texts = h.repo.texts()
        for (i in 0 until 30) assertTrue("c0p$i", "c0p$i" in texts)
    }

    @Test
    fun `retry reaches the engine`() = runTest(main.dispatcher) {
        val repo = FakeTranslationRepository().apply { failOn += "c0p1" }
        val h = harness(book(30), repo = repo)
        open(h)
        h.vm.onVisibleRange(0, 0, 0, 2)
        advanceUntilIdle()
        assertTrue("expected Error, was ${h.success().translationState}", h.success().translationState is TranslationState.Error)

        repo.failOn.clear()
        h.vm.retryTranslation()
        advanceUntilIdle()

        assertEquals(TranslationState.Idle, h.success().translationState)
        assertEquals("ru:c0p1", h.text(0, 1))
    }

    /** The Library card reads this; by chapter, a one-chapter book showed 0% there and 100% in the reader. */
    @Test
    fun `the reading position saves paragraph progress for the Library`() = runTest(main.dispatcher) {
        val h = harness(book(10))
        open(h)
        h.vm.onReadingPositionChanged(ReadingPosition(0, 5, 0))
        assertEquals(0.5f, h.prefs.progress.getValue(h.uri.toString()), 0.0001f)
    }

    /**
     * Saved at (1, 0, 0): what the reader persists at the first real paragraph of a book whose
     * first chapter is empty. A saved START would not discriminate: it coerces to START, which a
     * plain `== START` check also treats as "not started".
     */
    @Test
    fun `an empty first chapter does not mark the book started`() = runTest(main.dispatcher) {
        val h = harness(book(0, 3))
        h.prefs.saveReadingPosition(h.uri.toString(), ReadingPosition(1, 0, 0))
        val loaded = open(h)
        assertNull("pendingJump after load", loaded.pendingJump)

        h.vm.onReadingPositionChanged(ReadingPosition(1, 0, 0))
        assertTrue("excerpt at the first real paragraph: ${h.prefs.excerpts}", h.prefs.excerpts.isEmpty())

        h.vm.onReadingPositionChanged(ReadingPosition(1, 1, 0))
        assertEquals("c1p1", h.prefs.excerpts[h.uri.toString()])
    }

    // ── What was saved under versionCode 32 ─────────────────────────────────────────────────────

    /** Two chapters; version 32 had the second one's last paragraph, a quote, before the rest. */
    private fun quoteMoved(): Book {
        val book = book(4, 4)
        return book.copy(
            earlier = EarlierLayout(
                listOf(
                    EarlierChapter(0, EarlierParagraphs(4)),
                    EarlierChapter(1, EarlierParagraphs.of(intArrayOf(3, 0, 1, 2), quotes = 1, opening = 0)),
                )
            )
        )
    }

    @Test
    fun `a place saved under version 32 is where the reader opens the book, and is not moved again`() = runTest(main.dispatcher) {
        val h = harness(quoteMoved())
        val uri = h.uri.toString()
        h.prefs.positions[uri] = ReadingPosition(1, 3, 37) // its number then; "c1p2" today
        h.prefs.progress[uri] = 0.875f

        val loaded = open(h)

        assertEquals(ReadingPosition(1, 2, 37), loaded.position)
        assertEquals(ReaderJump(ReadingPosition(1, 2, 37)), loaded.pendingJump)
        assertEquals(ReadingPosition(1, 2, 37), h.prefs.positions[uri])
        assertEquals(0.75f, h.prefs.progress.getValue(uri), 0.0001f)
        assertEquals(listOf(uri), h.library.carried)

        val again = ReaderViewModelHarness(quoteMoved(), prefs = h.prefs, ioDispatcher = main.dispatcher)
        assertEquals(uri, again.uri.toString())
        assertEquals(ReadingPosition(1, 2, 37), open(again).position)
    }

    /**
     * The paragraph of the place cannot be found (a fault in the parser). Opened at the old number, the
     * reader would save that number as one of today's with the first scroll.
     */
    @Test
    fun `a place whose paragraph is not found opens at its chapter's start and stays carried over`() = runTest(main.dispatcher) {
        val h = harness(quoteMoved().lostIn(1))
        val uri = h.uri.toString()
        h.prefs.positions[uri] = ReadingPosition(1, 3, 37)
        h.prefs.progress[uri] = 0.875f

        val loaded = open(h)

        assertEquals(ReadingPosition(1, 0, 0), loaded.position)
        assertEquals(ReaderJump(ReadingPosition(1, 0, 0)), loaded.pendingJump)
        assertEquals(ReadingPosition(1, 0, 0), h.prefs.positions[uri])
        assertEquals(0.5f, h.prefs.progress.getValue(uri), 0.0001f)
        assertEquals("marked", BookLayout.TODAY, h.prefs.layouts[uri])
        assertEquals(listOf("The paragraph of a saved place was not found"), h.crash.recorded.map { it.second })

        h.vm.onReadingPositionChanged(loaded.position.copy(offset = 12)) // the first scroll
        assertEquals(ReadingPosition(1, 0, 12), h.prefs.positions[uri])
        val again = ReaderViewModelHarness(quoteMoved(), prefs = h.prefs, ioDispatcher = main.dispatcher)
        assertEquals("not moved again", ReadingPosition(1, 0, 12), open(again).position)
    }

    /**
     * A reader screen that Android restores after the update brings its list back at the item of the old
     * place. Without a jump it would stay there and save that as today's place.
     */
    @Test
    fun `a place carried over to the book's start is jumped to, once`() = runTest(main.dispatcher) {
        val quoteFirst = book(4, 4).copy(
            earlier = EarlierLayout(
                listOf(
                    EarlierChapter(0, EarlierParagraphs.of(intArrayOf(3, 0, 1, 2), quotes = 1, opening = 0)),
                    EarlierChapter(1, EarlierParagraphs(4)),
                )
            )
        )
        val h = harness(quoteFirst)
        h.prefs.positions[h.uri.toString()] = ReadingPosition(0, 0, 37) // in the quote

        val loaded = open(h)

        assertEquals(ReadingPosition.START, loaded.position)
        assertEquals(ReaderJump(ReadingPosition.START, atChapterStart = true), loaded.pendingJump)

        val again = ReaderViewModelHarness(quoteFirst, prefs = h.prefs, ioDispatcher = main.dispatcher)
        assertNull("in today's numbers already", open(again).pendingJump)
        assertNull("never read", open(harness(quoteFirst)).pendingJump)
    }

    @Test
    fun `a place that did not reach the disk is reported and the book opens at it`() = runTest(main.dispatcher) {
        val prefs = FakeReadingPreferences().apply { failCarry = IOException("boom") }
        val h = harness(quoteMoved(), prefs = prefs)
        prefs.positions[h.uri.toString()] = ReadingPosition(1, 3, 37)

        assertEquals("today's number, not the old one", ReadingPosition(1, 2, 37), open(h).position)

        assertEquals(listOf("The place in a book was not carried over"), h.crash.recorded.map { it.second })
        assertEquals("the bookmarks do not wait for the place", listOf(h.uri.toString()), h.library.carried)
        h.vm.toggleBookmarkAtCurrentPosition()
        advanceUntilIdle()
        assertEquals("nor does a new bookmark", 1, h.bookmarks.bookmarks.value.size)
    }

    /** A number of today written among old ones would be carried over with them at the next open. */
    @Test
    fun `no bookmark or word is written into a book whose old ones could not be carried over`() = runTest(main.dispatcher) {
        val library = FakeBookLibraryRepository().apply { failCarry = IOException("disk full") }
        val h = harness(book(3), library = library)
        h.prefs.positions[h.uri.toString()] = ReadingPosition(0, 1, 0)
        assertEquals("the place does not wait for the bookmarks", ReadingPosition(0, 1, 0), open(h).position)
        fun saveWord() {
            h.vm.selectWord("c0p1", 0, 1, 0, 4)
            advanceUntilIdle()
            h.vm.saveWord("c0p1", 0, 1)
            advanceUntilIdle()
        }

        h.vm.toggleBookmarkAtCurrentPosition()
        saveWord()
        assertEquals(0, h.bookmarks.bookmarks.value.size)
        assertEquals(0, h.savedWords.words.value.size)
        assertEquals("each write tried again first", 3, h.library.carried.size)
        assertEquals(3, h.crash.recorded.size)

        library.failCarry = null
        h.vm.toggleBookmarkAtCurrentPosition()
        saveWord()
        assertEquals(1, h.bookmarks.bookmarks.value.size)
        assertEquals(1, h.savedWords.words.value.size)
        assertEquals("once done it is not asked for again", 4, h.library.carried.size)
    }

    /**
     * Toggling illustrations rebuilds the item list (illustrations are items, paragraphs are not
     * renumbered), so the list's old item index now points at a different paragraph. Found on a
     * device: the view slid ~5 paragraphs and that wrong spot was then saved as the position.
     * The fix re-anchors the reader on the paragraph it was showing, via the one jump path.
     */
    @Test
    fun `toggling illustrations re-anchors the reader on the current paragraph`() = runTest(main.dispatcher) {
        val h = harness(book(3, 4))
        open(h)
        h.vm.onReadingPositionChanged(ReadingPosition(2, 1, 37))
        advanceUntilIdle()

        h.vm.updateAppearance { it.copy(showIllustrations = !it.showIllustrations) }
        advanceUntilIdle()

        assertEquals(ReaderJump(ReadingPosition(2, 1, 37)), h.success().pendingJump)
    }

    @Test
    fun `other appearance changes do not jump`() = runTest(main.dispatcher) {
        val h = harness(book(3, 4))
        open(h)
        h.vm.onReadingPositionChanged(ReadingPosition(2, 1, 37))
        advanceUntilIdle()

        h.vm.updateAppearance { it.copy(textSize = it.textSize + 2f) }
        advanceUntilIdle()

        assertNull(h.success().pendingJump)
    }

    /** The picker used to scroll the list itself; a chapter is a jump like any other. */
    @Test
    fun `choosing a chapter asks for a jump to that chapter's masthead`() = runTest(main.dispatcher) {
        val h = harness(book(3, 4))
        open(h)

        h.vm.selectChapter(1)
        advanceUntilIdle()

        assertEquals(ReaderJump(ReadingPosition(1, 0, 0), atChapterStart = true), h.success().pendingJump)
        assertEquals(ReadingPosition(1, 0, 0), h.success().position)

        h.vm.consumePendingJump()
        h.vm.selectChapter(2)
        h.vm.selectChapter(-1)
        advanceUntilIdle()
        assertNull("a chapter the book does not have is not a jump", h.success().pendingJump)
    }

    @Test
    fun `jumping to a bookmark sets and then clears pendingJump`() = runTest(main.dispatcher) {
        val h = harness(book(3, 4))
        open(h)

        h.vm.jumpToBookmark(1, 2)
        advanceUntilIdle()
        assertEquals(ReaderJump(ReadingPosition(1, 2, 0)), h.success().pendingJump)

        h.vm.consumePendingJump()
        advanceUntilIdle()
        assertNull(h.success().pendingJump)
    }

    /**
     * The engine resets asynchronously, so the VM still shows the old translations for the frames
     * between setTargetLanguage and the engine's reset (observed: exactly one such frame). From the
     * reset on (the first snapshot that differs from the pre-change translations) no snapshot may
     * carry Russian text. StateFlow conflation may skip snapshots, which can only hide a leak.
     *
     * What this pins: the VM forwards the change and the engine's reset clears the old translations
     * and re-translates the viewport. It cannot catch a late old-language result: the viewport is
     * fully translated before the change, so no old-epoch segment is in flight when it happens. That
     * epoch guard is covered by ReaderTranslationEngineTest (E2), not here.
     */
    @Test
    fun `a target change clears translations and no old-language text appears later`() = runTest(main.dispatcher) {
        val h = harness(book(20))
        open(h)
        h.vm.onVisibleRange(0, 0, 0, 9)
        advanceUntilIdle()
        assertEquals("precondition", "ru:c0p0", h.text(0, 0))
        val before = h.success().chapterTranslations

        val seen: MutableList<Map<Int, List<String>>> = Collections.synchronizedList(mutableListOf())
        backgroundScope.launch(start = CoroutineStart.UNDISPATCHED) {
            h.vm.uiState.collect { (it as? ReaderUiState.Success)?.let { s -> seen += s.chapterTranslations } }
        }
        h.vm.setTargetLanguage(Language.GERMAN)
        advanceUntilIdle()

        val afterReset = seen.dropWhile { it == before }
        assertTrue("the engine never published a reset", afterReset.isNotEmpty())
        val leaked = afterReset.flatMap { it.values.flatten() }.filter { it.startsWith("ru:") }.distinct()
        assertTrue("old-language text after the reset: $leaked", leaked.isEmpty())
        for (i in 0..9) assertEquals("de:c0p$i", h.text(0, i))
    }

    /**
     * DeepL is current and on screen (a stale key, or a fallback in the real repository). Saving a new
     * key must re-plan the screen only once the key is durable: a re-plan before it would resolve the
     * provider with the old (or no) key, and nothing would re-plan after the write since the provider
     * didn't change. The fake translates any provider, so a DeepL request is the observable re-plan.
     */
    @Test
    fun `saving a key retranslates the screen only after the key is stored`() = runTest(main.dispatcher) {
        val settings = FakeTranslatorSettings(current = TranslationProvider.DEEPL)
        val h = harness(book(20), settings = settings)
        open(h)
        h.vm.onVisibleRange(0, 0, 0, 4)
        advanceUntilIdle()
        val visible = (0..4).map { "c0p$it" }
        fun deeplCounts() = h.repo.servedBy(TranslationProvider.DEEPL).let { d -> visible.map { v -> d.count { it == v } } }
        val before = deeplCounts()
        assertEquals("precondition", List(5) { 1 }, before)
        val write = CompletableDeferred<Unit>()
        settings.writeDelay = { write.await() }

        h.vm.configureProvider(TranslationProvider.DEEPL, "k", null)
        advanceUntilIdle()
        assertEquals("re-requested with DeepL before the key was stored", before, deeplCounts())

        write.complete(Unit)
        advanceUntilIdle()
        val after = deeplCounts()
        for (i in 0..4) assertTrue("c0p$i not re-requested with DeepL after the key write: $after", after[i] > before[i])
        assertEquals("ru:c0p0", h.text(0, 0))
    }

    /**
     * The dialog's old race: the provider was selected before its key was written, so the screen was
     * re-planned against a provider with no key. Nothing may be sent to the new provider until the
     * save (key, then selection) has returned.
     */
    @Test
    fun `saving a key for a new provider sends nothing to it until the key is stored`() = runTest(main.dispatcher) {
        val settings = FakeTranslatorSettings(current = TranslationProvider.QUICK_TRANSLATE)
        val h = harness(book(20), settings = settings)
        open(h)
        h.vm.onVisibleRange(0, 0, 0, 4)
        advanceUntilIdle()
        assertTrue("precondition", "c0p0" in h.repo.servedBy(TranslationProvider.QUICK_TRANSLATE))
        val write = CompletableDeferred<Unit>()
        settings.writeDelay = { write.await() }

        h.vm.configureProvider(TranslationProvider.DEEPL, "k", null)
        advanceUntilIdle()
        assertEquals("sent to DeepL before its key was stored", emptyList<String>(), h.repo.servedBy(TranslationProvider.DEEPL))

        write.complete(Unit)
        advanceUntilIdle()
        val deepl = h.repo.servedBy(TranslationProvider.DEEPL)
        for (i in 0..4) assertTrue("c0p$i not requested with DeepL after the key write: $deepl", "c0p$i" in deepl)
    }

    /**
     * Pins that the switch to ML Kit reaches the engine (observed failing when the config collector
     * doesn't notify the engine). The VM's own invalidate() after clear is not what makes this pass:
     * the provider change already resets the engine, so dropping it leaves this test green.
     */
    @Test
    fun `clearing the current provider's key switches to ML Kit and retranslates`() = runTest(main.dispatcher) {
        val settings = FakeTranslatorSettings(current = TranslationProvider.DEEPL, configured = setOf(TranslationProvider.DEEPL))
        val h = harness(book(20), settings = settings)
        open(h)
        h.vm.onVisibleRange(0, 0, 0, 4)
        advanceUntilIdle()
        assertTrue("precondition", "c0p0" in h.repo.servedBy(TranslationProvider.DEEPL))

        h.vm.clearProvider(TranslationProvider.DEEPL)
        advanceUntilIdle()

        assertEquals(TranslationProvider.MLKIT, h.success().translatorProvider)
        val mlkit = h.repo.servedBy(TranslationProvider.MLKIT)
        for (i in 0..4) assertTrue("c0p$i not retranslated with ML Kit: $mlkit", "c0p$i" in mlkit)
    }

    @Test
    fun `selecting a provider reaches the engine`() = runTest(main.dispatcher) {
        val h = harness(book(20))
        open(h)
        h.vm.onVisibleRange(0, 0, 0, 4)
        advanceUntilIdle()

        h.vm.selectProvider(TranslationProvider.AZURE)
        advanceUntilIdle()

        val azure = h.repo.servedBy(TranslationProvider.AZURE)
        for (i in 0..4) assertTrue("c0p$i not re-requested with Azure: $azure", "c0p$i" in azure)
    }

    /**
     * Activity recreation re-runs ReaderScreen's LaunchedEffect(filePath) → loadBook on the same VM.
     * A reload is asynchronous (parse on the real Dispatchers.IO), so this waits a bounded wall-clock
     * window for a second parse; without the guard it shows up well within it.
     */
    @Test
    fun `reloading the same book keeps its translations`() = runTest(main.dispatcher) {
        val h = harness(book(20))
        open(h)
        h.vm.onVisibleRange(0, 0, 0, 4)
        advanceUntilIdle()
        assertEquals("precondition", "ru:c0p0", h.text(0, 0))
        val translations = h.success().chapterTranslations
        val calls = h.repo.calls.size

        h.vm.loadBook(h.uri)
        val reparsed = pollUntil(RELOAD_WINDOW_MS) { h.parser.parses.get() > 1 }

        assertFalse("the book was parsed again", reparsed)
        assertEquals(1, h.parser.parses.get())
        assertEquals(translations, h.success().chapterTranslations)
        assertEquals("nothing retranslated", calls, h.repo.calls.size)
    }

    @Test
    fun `earlier chapters keep their translations after a forward jump`()= runTest(main.dispatcher) {
        val h = harness(book(10, 10, 10))
        open(h)
        h.vm.onVisibleRange(0, 0, 0, 4)
        advanceUntilIdle()
        for (i in 0..4) assertEquals("precondition", "ru:c0p$i", h.text(0, i))

        h.vm.jumpToBookmark(2, 0)
        advanceUntilIdle()
        assertEquals("the jump moved the viewport", "ru:c2p0", h.text(2, 0))

        for (i in 0..4) assertEquals("ru:c0p$i", h.text(0, i))
    }

    @Test
    fun `a word whose provider has no key fails in the popup with the short error`() = runTest(main.dispatcher) {
        val repo = FakeTranslationRepository().apply { resolution = { Resolution.NotConfigured(it) } }
        val h = harness(book(5), repo = repo)
        open(h)
        advanceUntilIdle()

        h.vm.selectWord("c0p1", chapterIndex = 0, paragraphIndex = 1, startChar = 0, endChar = 4)
        advanceUntilIdle()

        val provider = h.success().translatorProvider
        assertEquals(
            SelectionTranslation.Failed("${provider.displayName} API key isn't set"),
            h.success().wordSelection?.translation,
        )
    }

    /** One paragraph, "run fast now", so a handle drag can widen "run" to a sentence. */
    private fun runBook() = Book(
        title = "T", author = "A", filePath = "/b",
        chapters = listOf(Chapter(index = 0, title = "C0", paragraphs = listOf("run fast now"))),
    )

    @Test
    fun `dragging and releasing sends one request`() = runTest(main.dispatcher) {
        val h = harness(runBook())
        open(h)
        h.vm.selectWord("run", chapterIndex = 0, paragraphIndex = 0, startChar = 0, endChar = 3)
        advanceUntilIdle()
        val before = h.repo.texts().size

        h.vm.updateWordSelectionRange(0, 8)
        h.vm.updateWordSelectionRange(0, 12)
        advanceUntilIdle()
        assertEquals("requests while dragging", emptyList<String>(), h.repo.texts().drop(before))
        assertEquals(SelectionTranslation.Pending, h.success().wordSelection?.translation)

        h.vm.endWordSelectionDrag()
        advanceUntilIdle()
        assertEquals("requests after the release", listOf("run fast now"), h.repo.texts().drop(before))
        assertEquals(SelectionTranslation.Ready("ru:run fast now"), h.success().wordSelection?.translation)
    }

    @Test
    fun `saving uses the popup translation without a second request`() = runTest(main.dispatcher) {
        val h = harness(runBook())
        open(h)
        h.vm.selectWord("run", chapterIndex = 0, paragraphIndex = 0, startChar = 0, endChar = 3)
        advanceUntilIdle()
        assertEquals("precondition", SelectionTranslation.Ready("ru:run"), h.success().wordSelection?.translation)
        val before = h.repo.texts().size

        h.vm.saveWord("run", chapterIndex = 0, paragraphIndex = 0)
        advanceUntilIdle()

        assertEquals("requests made by the save", emptyList<String>(), h.repo.texts().drop(before))
        assertEquals("ru:run", h.savedWords.words.value.single().translation)
    }

    @Test
    fun `save does nothing until the translation is ready`() = runTest(main.dispatcher) {
        val h = harness(runBook())
        open(h)
        val gate = CompletableDeferred<Unit>().also { h.repo.gates["run"] = it }
        h.vm.selectWord("run", chapterIndex = 0, paragraphIndex = 0, startChar = 0, endChar = 3)
        advanceUntilIdle()
        assertTrue("precondition", h.success().wordSelection?.translation is SelectionTranslation.Translating)

        h.vm.saveWord("run", chapterIndex = 0, paragraphIndex = 0)
        advanceUntilIdle()

        assertEquals("saved before the translation was ready", emptyList<Any>(), h.savedWords.words.value)
        gate.complete(Unit)
        advanceUntilIdle()
    }

    @Test
    fun `save does nothing when the translation failed`() = runTest(main.dispatcher) {
        val repo = FakeTranslationRepository().apply { resolution = { Resolution.NotConfigured(it) } }
        val h = harness(runBook(), repo = repo)
        open(h)
        h.vm.selectWord("run", chapterIndex = 0, paragraphIndex = 0, startChar = 0, endChar = 3)
        advanceUntilIdle()
        assertTrue("precondition", h.success().wordSelection?.translation is SelectionTranslation.Failed)

        h.vm.saveWord("run", chapterIndex = 0, paragraphIndex = 0)
        advanceUntilIdle()

        assertEquals("saved a failed translation", emptyList<Any>(), h.savedWords.words.value)
    }

    /**
     * A Ready popup translated into Russian must not survive a switch to German: Save would store the
     * Russian text as a German translation (saveWord reads the target at save time).
     */
    @Test
    fun `a target change drops the selection so Save can't store the old-language text`() = runTest(main.dispatcher) {
        val h = harness(runBook())
        open(h)
        h.vm.selectWord("run", chapterIndex = 0, paragraphIndex = 0, startChar = 0, endChar = 3)
        advanceUntilIdle()
        assertEquals("precondition", SelectionTranslation.Ready("ru:run"), h.success().wordSelection?.translation)

        h.vm.setTargetLanguage(Language.GERMAN)
        advanceUntilIdle()
        assertNull("the selection survived the target change", h.success().wordSelection)

        h.vm.saveWord("run", chapterIndex = 0, paragraphIndex = 0)
        advanceUntilIdle()
        assertEquals("saved the old-language translation", emptyList<Any>(), h.savedWords.words.value)
    }

    @Test
    fun `a provider change drops the selection`() = runTest(main.dispatcher) {
        val h = harness(runBook())
        open(h)
        h.vm.selectWord("run", chapterIndex = 0, paragraphIndex = 0, startChar = 0, endChar = 3)
        advanceUntilIdle()
        assertEquals("precondition", SelectionTranslation.Ready("ru:run"), h.success().wordSelection?.translation)

        h.vm.selectProvider(TranslationProvider.AZURE)
        advanceUntilIdle()

        assertNull("the selection survived the provider change", h.success().wordSelection)
    }

    /** A new key for the current provider changes no provider, so only configureProvider can drop it. */
    @Test
    fun `saving a key for the current provider drops the selection`() = runTest(main.dispatcher) {
        val settings = FakeTranslatorSettings(current = TranslationProvider.DEEPL)
        val h = harness(runBook(), settings = settings)
        open(h)
        h.vm.selectWord("run", chapterIndex = 0, paragraphIndex = 0, startChar = 0, endChar = 3)
        advanceUntilIdle()
        assertEquals("precondition", SelectionTranslation.Ready("ru:run"), h.success().wordSelection?.translation)

        h.vm.configureProvider(TranslationProvider.DEEPL, "k", null)
        advanceUntilIdle()

        assertNull("the selection survived the key change", h.success().wordSelection)
    }

    private companion object {
        const val RELOAD_WINDOW_MS = 1_500L
    }

    @Test
    fun `the notice that the reader's translator is gone shows until dismissed, then never again`() = runTest(main.dispatcher) {
        val settings = FakeTranslatorSettings(current = TranslationProvider.BERGAMOT).apply {
            mutableConfig.value = mutableConfig.value.copy(notice = "LibreTranslate is no longer supported — switched to Offline HQ.")
        }
        val h = harness(book(5), settings = settings)
        open(h)
        advanceUntilIdle()

        assertEquals("LibreTranslate is no longer supported — switched to Offline HQ.", h.success().translatorNotice)
        assertFalse("not acknowledged before the reader dismissed it", "noticeShown" in settings.log)

        h.vm.dismissTranslatorNotice()
        advanceUntilIdle()

        assertEquals(null, h.success().translatorNotice)
        assertEquals(listOf("noticeShown"), settings.log.filter { it == "noticeShown" })
    }
}

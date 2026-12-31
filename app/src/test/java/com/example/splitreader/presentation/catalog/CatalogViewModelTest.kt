package com.example.splitreader.presentation.catalog

import com.example.splitreader.fakes.UriOnlyLibrary
import com.example.splitreader.fakes.sameBookFor
import android.app.Application
import android.net.Uri
import androidx.test.core.app.ApplicationProvider
import com.example.splitreader.domain.catalog.CatalogNotABookException
import com.example.splitreader.domain.catalog.CatalogUnavailableException
import com.example.splitreader.domain.model.Book
import com.example.splitreader.domain.model.CatalogBook
import com.example.splitreader.domain.model.CatalogPage
import com.example.splitreader.domain.model.CatalogSource
import com.example.splitreader.domain.model.LibraryBook
import com.example.splitreader.domain.repository.BookLibraryRepository
import com.example.splitreader.domain.repository.CatalogRepository
import com.example.splitreader.domain.repository.EntitlementRepository
import com.example.splitreader.domain.usecase.AddBookToLibraryUseCase
import com.example.splitreader.domain.usecase.AddBookToLibraryUseCase.Companion.FREE_BOOK_LIMIT
import com.example.splitreader.domain.usecase.ParseBookUseCase
import com.example.splitreader.fakes.FakeBookParser
import com.example.splitreader.fakes.FakeCrashReporter
import com.example.splitreader.presentation.reader.MainDispatcherRule
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.UnconfinedTestDispatcher
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import java.io.File

/**
 * CAT-008: re-reading a catalog book the library already owns must open it, never show the
 * "library is full" dialog. [CatalogViewModel.downloadAndOpen] used to gate on
 * `addBookToLibraryUseCase.canAddNew(null)` *before* it knew the book's uri, so the "re-opening an
 * owned book is an upsert, never new" rule could never match — a free user at the cap got the limit
 * dialog even when tapping "Read" on a book they already owned. The fix: ask
 * [CatalogRepository.localUriFor] for the book's deterministic uri *before* gating, and check that.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34], application = Application::class)
class CatalogViewModelTest {

    @get:Rule val main = MainDispatcherRule(UnconfinedTestDispatcher())

    /** Deterministic in-memory stand-in for the real EpubDownloader-backed repository. */
    private class FakeCatalogRepository(private val dir: File) : CatalogRepository {
        val downloadCalls = mutableListOf<CatalogBook>()
        var cancelDownload = false
        /** When set, every download fails with it (e.g. the source is down for maintenance). */
        var downloadFailure: Exception? = null
        /**
         * When set, a search cancelled while waiting on [searchGate] surfaces this instead of the
         * cancellation, like a blocking call (OkHttp execute()) that times out after being superseded.
         */
        var failureAfterCancel: Exception? = null
        /** When set, every search waits for it (a slow source), so a newer search cancels the older one. */
        var searchGate: CompletableDeferred<CatalogPage>? = null
        val searches = mutableListOf<String>()
        /** What a search without [searchGate] answers. */
        var listing: List<CatalogBook> = emptyList()
        /** When set, every search fails with it. */
        var searchFailure: Exception? = null
        override suspend fun search(query: String, source: CatalogSource, page: Int): CatalogPage {
            searches += query
            searchFailure?.let { throw it }
            val gate = searchGate ?: return CatalogPage(listing, false)
            val failure = failureAfterCancel ?: return gate.await()
            try {
                return gate.await()
            } catch (c: kotlinx.coroutines.CancellationException) {
                throw failure
            }
        }
        /** When set, every download waits for it (a slow mirror) before failing or finishing. */
        var downloadGate: CompletableDeferred<Unit>? = null
        override suspend fun downloadEpub(book: CatalogBook): Uri {
            downloadCalls += book
            downloadGate?.await()
            if (cancelDownload) throw kotlinx.coroutines.CancellationException("cancelled")
            downloadFailure?.let { throw it }
            val file = fileFor(book)
            if (!file.exists()) file.writeBytes(ByteArray(8))
            return Uri.fromFile(file)
        }
        override fun localUriFor(book: CatalogBook): Uri = Uri.fromFile(fileFor(book))
        private fun fileFor(book: CatalogBook): File =
            File(dir, "${book.source.name.lowercase()}_${book.id.replace('/', '_')}.epub")
    }

    private class FakeLibrary(
        var count: Int = 0,
        val existing: MutableSet<String> = mutableSetOf(),
    ) : UriOnlyLibrary {
        override suspend fun saveBook(book: Book) {
            if (book.filePath !in existing) {
                existing += book.filePath
                count++
            }
        }
        override suspend fun bookCount(): Int = count
        override suspend fun exists(uri: String): Boolean = uri in existing
        private val listed = MutableStateFlow(existing.toList())
        override fun getAllBooks(): Flow<List<LibraryBook>> =
            listed.map { uris -> uris.map { LibraryBook(it, "T", "A", null, 0, 1, null) } }
        override suspend fun touchBook(uri: String) = Unit
        override suspend fun deleteBook(uri: String) = removeBook(uri)
        override suspend fun removeBook(uri: String) { existing -= uri; listed.value = existing.toList() }
    }

    private class FakeEntitlement(premium: Boolean) : EntitlementRepository {
        private val state = MutableStateFlow(premium)
        override val isPremium: Flow<Boolean> = state
        override fun setPremium(premium: Boolean) { state.value = premium }
    }

    private fun catalogBook(id: String = "1661") = CatalogBook(
        source = CatalogSource.GUTENBERG,
        id = id,
        title = "The Adventures of Sherlock Holmes",
        author = "Arthur Conan Doyle",
        languages = listOf("en"),
        coverUrl = null,
        epubUrl = "https://www.gutenberg.org/ebooks/$id.epub.images",
    )

    private val crash = FakeCrashReporter()

    private fun viewModel(
        catalogRepository: FakeCatalogRepository,
        library: FakeLibrary,
        premium: Boolean = false,
    ): CatalogViewModel {
        val context = ApplicationProvider.getApplicationContext<Application>()
        return CatalogViewModel(
            catalogRepository = catalogRepository,
            parseBookUseCase = ParseBookUseCase(
                setOf(FakeBookParser(Book(title = "T", author = "A", chapters = emptyList(), filePath = ""))),
                context,
                FakeCrashReporter(),
            ),
            addBookToLibraryUseCase = AddBookToLibraryUseCase(library, FakeEntitlement(premium), sameBookFor(library)),
            library = library,
            crashReporter = crash,
        )
    }

    @Test
    fun `re-reading an owned catalog book at the free-tier limit opens it, no limit dialog`() = runTest(main.dispatcher) {
        val context = ApplicationProvider.getApplicationContext<Application>()
        val dir = File(context.cacheDir, "catalog-test-1").apply { mkdirs() }
        val repo = FakeCatalogRepository(dir)
        val book = catalogBook()
        val ownedUri = repo.localUriFor(book).toString()
        val library = FakeLibrary(count = FREE_BOOK_LIMIT, existing = mutableSetOf(ownedUri, "/a.epub", "/b.epub"))
        val vm = viewModel(repo, library)
        val navigated = mutableListOf<String>()
        val collector = backgroundScope.launch { vm.navigationEvent.collect { navigated += it } }

        vm.downloadAndOpen(book)
        awaitReal { navigated.isNotEmpty() || vm.uiState.value.showLimitDialog }

        assertFalse(
            "re-opening an owned catalog book must never hit the free-tier limit dialog",
            vm.uiState.value.showLimitDialog,
        )
        assertEquals(listOf(ownedUri), navigated)
        collector.cancel()
    }

    @Test
    fun `downloading a genuinely new book at the free-tier limit shows the limit dialog and never downloads`() = runTest(main.dispatcher) {
        val context = ApplicationProvider.getApplicationContext<Application>()
        val dir = File(context.cacheDir, "catalog-test-2").apply { mkdirs() }
        val repo = FakeCatalogRepository(dir)
        val book = catalogBook(id = "84")
        val library = FakeLibrary(count = FREE_BOOK_LIMIT, existing = mutableSetOf("/a.epub", "/b.epub", "/c.epub"))
        val vm = viewModel(repo, library)

        vm.downloadAndOpen(book)
        awaitReal { vm.uiState.value.showLimitDialog }

        assertTrue(vm.uiState.value.showLimitDialog)
        assertTrue("a blocked download must never touch the network/disk", repo.downloadCalls.isEmpty())
    }

    @Test
    fun `an owned catalog book below the cap opens normally`() = runTest(main.dispatcher) {
        val context = ApplicationProvider.getApplicationContext<Application>()
        val dir = File(context.cacheDir, "catalog-test-3").apply { mkdirs() }
        val repo = FakeCatalogRepository(dir)
        val book = catalogBook()
        val ownedUri = repo.localUriFor(book).toString()
        val library = FakeLibrary(count = 1, existing = mutableSetOf(ownedUri))
        val vm = viewModel(repo, library)
        val navigated = mutableListOf<String>()
        val collector = backgroundScope.launch { vm.navigationEvent.collect { navigated += it } }

        vm.downloadAndOpen(book)
        awaitReal { navigated.isNotEmpty() }

        assertFalse(vm.uiState.value.showLimitDialog)
        assertEquals(listOf(ownedUri), navigated)
        collector.cancel()
    }

    @Test
    fun `premium can add a genuinely new catalog book even at the cap`() = runTest(main.dispatcher) {
        val context = ApplicationProvider.getApplicationContext<Application>()
        val dir = File(context.cacheDir, "catalog-test-4").apply { mkdirs() }
        val repo = FakeCatalogRepository(dir)
        val book = catalogBook(id = "84")
        val library = FakeLibrary(count = FREE_BOOK_LIMIT, existing = mutableSetOf("/a.epub", "/b.epub", "/c.epub"))
        val vm = viewModel(repo, library, premium = true)
        val navigated = mutableListOf<String>()
        val collector = backgroundScope.launch { vm.navigationEvent.collect { navigated += it } }

        vm.downloadAndOpen(book)
        awaitReal { navigated.isNotEmpty() }

        assertFalse(vm.uiState.value.showLimitDialog)
        assertEquals(1, navigated.size)
        collector.cancel()
    }

    @Test
    fun `a cancelled download is not an error and is not reported`() = runTest(main.dispatcher) {
        val context = ApplicationProvider.getApplicationContext<Application>()
        val repo = FakeCatalogRepository(File(context.cacheDir, "catalog-test-5").apply { mkdirs() })
        repo.cancelDownload = true
        val vm = viewModel(repo, FakeLibrary())

        vm.downloadAndOpen(catalogBook())
        awaitReal { repo.downloadCalls.isNotEmpty() }
        runCurrent()

        assertEquals("cancellation must not show an error", null, vm.uiState.value.errorMessage)
        assertTrue("cancellation must not be reported as a crash: ${crash.recorded}", crash.recorded.isEmpty())
    }

    @Test
    fun `a search cancelled by a newer one shows no error and keeps loading`() = runTest(main.dispatcher) {
        val context = ApplicationProvider.getApplicationContext<Application>()
        val repo = FakeCatalogRepository(File(context.cacheDir, "catalog-test-6").apply { mkdirs() })
        val gate = CompletableDeferred<CatalogPage>()
        repo.searchGate = gate
        val vm = viewModel(repo, FakeLibrary())   // init: the default listing, still waiting
        runCurrent()

        vm.retry()                                 // a newer search cancels the waiting one
        runCurrent()

        assertEquals(listOf("", ""), repo.searches)
        assertEquals("a cancelled search is not an error", null, vm.uiState.value.errorMessage)
        assertTrue("the newer search is still loading", vm.uiState.value.isLoading)
        assertFalse("nothing was searched to completion yet", vm.uiState.value.hasSearched)
        gate.complete(CatalogPage(listOf(catalogBook()), false))
        runCurrent()
        assertEquals(listOf("1661"), vm.uiState.value.books.map { it.id })
        assertFalse(vm.uiState.value.isLoading)
    }

    // M2: an outage is expected, not a crash; it shows the readable message and is not reported.
    @Test
    fun `a download from a catalog that is down shows its message and is not reported`() = runTest(main.dispatcher) {
        val context = ApplicationProvider.getApplicationContext<Application>()
        val repo = FakeCatalogRepository(File(context.cacheDir, "catalog-test-7").apply { mkdirs() })
        val down = CatalogUnavailableException(CatalogSource.GUTENBERG)
        repo.downloadFailure = down
        val vm = viewModel(repo, FakeLibrary())

        vm.downloadAndOpen(catalogBook())
        awaitReal { vm.uiState.value.errorMessage != null }

        assertEquals(down.message, vm.uiState.value.errorMessage)
        assertEquals(null, vm.uiState.value.downloadingId)
        assertTrue("an outage must not be reported as a crash: ${crash.recorded}", crash.recorded.isEmpty())
    }

    // A login, donation or human-check page sent as the book: its own message, not a crash.
    @Test
    fun `a web page sent instead of the book shows its message and is not reported`() = runTest(main.dispatcher) {
        val context = ApplicationProvider.getApplicationContext<Application>()
        val repo = FakeCatalogRepository(File(context.cacheDir, "catalog-test-15").apply { mkdirs() })
        repo.downloadFailure = CatalogNotABookException()
        val vm = viewModel(repo, FakeLibrary())

        vm.downloadAndOpen(catalogBook())
        awaitReal { vm.uiState.value.errorMessage != null }

        assertEquals("The catalog sent a web page instead of the book. Try again later.", vm.uiState.value.errorMessage)
        assertEquals(null, vm.uiState.value.downloadingId)
        assertFalse(vm.uiState.value.searchFailed)
        assertTrue("not a crash report: ${crash.recorded}", crash.recorded.isEmpty())
    }

    // ── Standard Ebooks through the browser ─────────────────────────────────

    private fun pageBook(id: String = "jane-austen/emma") = CatalogBook(
        source = CatalogSource.STANDARD_EBOOKS, id = id, title = "Emma", author = "Jane Austen",
        languages = listOf("en"), coverUrl = null, pageUrl = "https://standardebooks.org/ebooks/$id",
    )

    @Test
    fun `a Standard Ebooks book not in the library opens its page, also at the limit, and downloads nothing`() = runTest(main.dispatcher) {
        val context = ApplicationProvider.getApplicationContext<Application>()
        for (count in listOf(0, FREE_BOOK_LIMIT)) {
            val repo = FakeCatalogRepository(File(context.cacheDir, "catalog-test-16").apply { mkdirs() })
            repo.listing = listOf(pageBook())
            val vm = viewModel(repo, FakeLibrary(count = count))
            val pages = mutableListOf<String>()
            val collector = backgroundScope.launch { vm.browserEvent.collect { pages += it } }
            runCurrent()
            assertTrue(vm.uiState.value.opensInBrowser(pageBook()))

            vm.downloadAndOpen(pageBook())
            runCurrent()

            assertEquals(listOf("https://standardebooks.org/ebooks/jane-austen/emma"), pages)
            assertFalse("the import of the file checks the limit, not the browser", vm.uiState.value.showLimitDialog)
            assertEquals(null, vm.uiState.value.downloadingId)
            assertTrue(repo.downloadCalls.isEmpty())
            collector.cancel()
        }
    }

    @Test
    fun `a double tap on Get in browser opens one page, another book's tap and a later one their own`() = runTest(main.dispatcher) {
        val context = ApplicationProvider.getApplicationContext<Application>()
        val repo = FakeCatalogRepository(File(context.cacheDir, "catalog-test-18").apply { mkdirs() })
        val emma = pageBook()
        val persuasion = pageBook("jane-austen/persuasion")
        repo.listing = listOf(emma, persuasion)
        val vm = viewModel(repo, FakeLibrary(count = 0))
        val pages = mutableListOf<String?>()
        val collector = backgroundScope.launch { vm.browserEvent.collect { pages += it } }
        runCurrent()

        vm.downloadAndOpen(emma)
        runCurrent()
        testScheduler.advanceTimeBy(300)
        vm.downloadAndOpen(emma)
        runCurrent()
        assertEquals("a double tap", listOf(emma.pageUrl), pages)

        vm.downloadAndOpen(persuasion)
        runCurrent()
        assertEquals("another book", listOf(emma.pageUrl, persuasion.pageUrl), pages)

        testScheduler.advanceTimeBy(1_001)
        runCurrent()
        vm.downloadAndOpen(persuasion)
        runCurrent()
        assertEquals("a tap after the reader is back", listOf(emma.pageUrl, persuasion.pageUrl, persuasion.pageUrl), pages)
        collector.cancel()
    }

    @Test
    fun `an owned Standard Ebooks book opens from its own file at the limit, with no download and no browser`() = runTest(main.dispatcher) {
        val context = ApplicationProvider.getApplicationContext<Application>()
        val repo = FakeCatalogRepository(File(context.cacheDir, "catalog-test-17").apply { mkdirs() })
        repo.listing = listOf(pageBook(), pageBook("jane-austen/persuasion"))
        val ownedUri = repo.localUriFor(pageBook()).toString()
        File(Uri.parse(ownedUri).path!!).writeBytes(ByteArray(8))
        val library = FakeLibrary(count = FREE_BOOK_LIMIT, existing = mutableSetOf(ownedUri, "/a.epub", "/b.epub"))
        val vm = viewModel(repo, library)
        val pages = mutableListOf<String>()
        val navigated = mutableListOf<String>()
        val collectors = listOf(
            backgroundScope.launch { vm.browserEvent.collect { pages += it } },
            backgroundScope.launch { vm.navigationEvent.collect { navigated += it } },
        )
        runCurrent()
        assertEquals(setOf("jane-austen/emma"), vm.uiState.value.ownedPageBooks)
        assertFalse(vm.uiState.value.opensInBrowser(pageBook()))
        assertTrue(vm.uiState.value.opensInBrowser(pageBook("jane-austen/persuasion")))

        vm.downloadAndOpen(pageBook())
        awaitReal { navigated.isNotEmpty() || pages.isNotEmpty() }

        assertEquals(listOf(ownedUri), navigated)
        assertTrue(pages.isEmpty())
        assertTrue("no request for its file", repo.downloadCalls.isEmpty())
        assertFalse(vm.uiState.value.showLimitDialog)
        assertEquals(null, vm.uiState.value.downloadingId)

        // The reader comes back and removes it in the Library: the row is right at once.
        library.removeBook(ownedUri)
        runCurrent()
        assertTrue(vm.uiState.value.opensInBrowser(pageBook()))
        vm.downloadAndOpen(pageBook())
        runCurrent()
        assertEquals(listOf(pageBook().pageUrl), pages)
        collectors.forEach { it.cancel() }
    }

    @Test
    fun `without a browser there is a message and no Retry, and the next tap clears it`() = runTest(main.dispatcher) {
        val context = ApplicationProvider.getApplicationContext<Application>()
        val repo = FakeCatalogRepository(File(context.cacheDir, "catalog-test-18").apply { mkdirs() })
        repo.listing = listOf(pageBook())
        val vm = viewModel(repo, FakeLibrary())
        runCurrent()

        vm.onNoBrowser()
        assertEquals("No browser is available to open this page.", vm.uiState.value.errorMessage)
        assertFalse(vm.uiState.value.searchFailed)

        vm.downloadAndOpen(pageBook())
        runCurrent()
        assertEquals(null, vm.uiState.value.errorMessage)
    }

    @Test
    fun `a book the app downloads never opens in the browser`() = runTest(main.dispatcher) {
        assertFalse(CatalogUiState().opensInBrowser(catalogBook()))
    }

    // M5: typing cancels the waiting search, and no newer search starts until the debounce ends, so
    // an error written by the cancelled one would stay on screen for the whole debounce.
    @Test
    fun `typing while a search is waiting shows no error during the debounce`() = runTest(main.dispatcher) {
        val context = ApplicationProvider.getApplicationContext<Application>()
        val repo = FakeCatalogRepository(File(context.cacheDir, "catalog-test-8").apply { mkdirs() })
        repo.searchGate = CompletableDeferred()
        val vm = viewModel(repo, FakeLibrary())   // init: the default listing, still waiting
        runCurrent()

        vm.onQueryChange("x")                      // cancels it; the new search waits for the debounce
        runCurrent()

        assertEquals("no newer search has started yet", listOf(""), repo.searches)
        assertEquals("a cancelled search is not an error", null, vm.uiState.value.errorMessage)
        assertFalse(vm.uiState.value.hasSearched)
    }

    // M7: a superseded search whose call fails anyway (a blocking call is not interrupted by
    // cancellation) must not write its error over the newer search.
    @Test
    fun `a superseded search that then fails shows no error`() = runTest(main.dispatcher) {
        val context = ApplicationProvider.getApplicationContext<Application>()
        val repo = FakeCatalogRepository(File(context.cacheDir, "catalog-test-9").apply { mkdirs() })
        repo.searchGate = CompletableDeferred()
        repo.failureAfterCancel = java.io.IOException("timeout")
        val vm = viewModel(repo, FakeLibrary())
        runCurrent()

        vm.onQueryChange("x")
        runCurrent()

        assertEquals("a superseded search's failure is not shown", null, vm.uiState.value.errorMessage)
        assertFalse(vm.uiState.value.hasSearched)
    }

    // I-2 (v31 review): a failed search used to leave the popular list on screen relabelled
    // "RESULTS", with its error hidden behind the list. The list keeps the label of what it is, and
    // the error (with a Retry, it is a search) is in the state for the banner above the list.
    @Test
    fun `a failed search keeps the popular list labelled POPULAR, with its error and a retry`() = runTest(main.dispatcher) {
        val context = ApplicationProvider.getApplicationContext<Application>()
        val repo = FakeCatalogRepository(File(context.cacheDir, "catalog-test-10").apply { mkdirs() })
        repo.listing = listOf(catalogBook())
        val vm = viewModel(repo, FakeLibrary())
        runCurrent()
        assertEquals("POPULAR", vm.uiState.value.listLabel)

        val down = CatalogUnavailableException(CatalogSource.GUTENBERG)
        repo.searchFailure = down
        vm.onQueryChange("dickens")
        advanceTimeBy(1_000)
        runCurrent()

        val state = vm.uiState.value
        assertEquals(listOf("1661"), state.books.map { it.id })
        assertEquals(down.message, state.errorMessage)
        assertEquals("the list on screen is still the popular one", "POPULAR", state.listLabel)
        assertTrue("a failed search offers Retry", state.searchFailed)

        repo.searchFailure = null
        repo.listing = listOf(catalogBook(id = "98"))
        vm.retry()
        runCurrent()
        assertEquals(listOf("98"), vm.uiState.value.books.map { it.id })
        assertEquals("RESULTS", vm.uiState.value.listLabel)
        assertEquals(null, vm.uiState.value.errorMessage)
        assertFalse(vm.uiState.value.searchFailed)
    }

    @Test
    fun `while a search is loading the shown list keeps its own label`() = runTest(main.dispatcher) {
        val context = ApplicationProvider.getApplicationContext<Application>()
        val repo = FakeCatalogRepository(File(context.cacheDir, "catalog-test-11").apply { mkdirs() })
        repo.listing = listOf(catalogBook())
        val vm = viewModel(repo, FakeLibrary())
        runCurrent()
        repo.searchGate = CompletableDeferred()

        vm.onQueryChange("dickens")
        advanceTimeBy(1_000)
        runCurrent()

        assertTrue(vm.uiState.value.isLoading)
        assertEquals("POPULAR", vm.uiState.value.listLabel)
    }

    @Test
    fun `a failed download with a list on screen keeps the list and its message, no retry`() = runTest(main.dispatcher) {
        val context = ApplicationProvider.getApplicationContext<Application>()
        val repo = FakeCatalogRepository(File(context.cacheDir, "catalog-test-12").apply { mkdirs() })
        repo.listing = listOf(catalogBook())
        repo.downloadFailure = java.io.IOException("Download failed: HTTP 404")
        val vm = viewModel(repo, FakeLibrary())
        runCurrent()

        vm.downloadAndOpen(catalogBook())
        awaitReal { vm.uiState.value.errorMessage != null }

        val state = vm.uiState.value
        assertEquals("Download failed: HTTP 404", state.errorMessage)
        assertEquals(listOf("1661"), state.books.map { it.id })
        assertFalse("Retry re-runs the search: not for a download", state.searchFailed)
        assertEquals("not an outage: reported", 1, crash.recorded.size)

        vm.dismissError()
        assertEquals(null, vm.uiState.value.errorMessage)
    }

    @Test
    fun `a download that fails after a failed search shows no search Retry`() = runTest(main.dispatcher) {
        val context = ApplicationProvider.getApplicationContext<Application>()
        val repo = FakeCatalogRepository(File(context.cacheDir, "catalog-test-14").apply { mkdirs() })
        repo.listing = listOf(catalogBook())
        val vm = viewModel(repo, FakeLibrary())
        runCurrent()
        repo.downloadGate = CompletableDeferred()
        repo.downloadFailure = java.io.IOException("Download failed: HTTP 404")
        vm.downloadAndOpen(catalogBook())
        awaitReal { vm.uiState.value.downloadingId != null }

        // While the slow download runs, a search fails…
        repo.searchFailure = java.net.SocketTimeoutException("timeout")
        vm.retry()
        runCurrent()
        assertTrue(vm.uiState.value.searchFailed)
        // …then the download fails: its banner must not offer Retry (that would re-run the search).
        repo.downloadGate!!.complete(Unit)
        awaitReal { vm.uiState.value.errorMessage == "Download failed: HTTP 404" }

        assertFalse("a download error has no search Retry", vm.uiState.value.searchFailed)
    }

    @Test
    fun `dismissing a search error clears its retry`() = runTest(main.dispatcher) {
        val context = ApplicationProvider.getApplicationContext<Application>()
        val repo = FakeCatalogRepository(File(context.cacheDir, "catalog-test-13").apply { mkdirs() })
        repo.listing = listOf(catalogBook())
        val vm = viewModel(repo, FakeLibrary())
        runCurrent()
        repo.searchFailure = java.net.SocketTimeoutException("timeout")
        vm.retry()
        runCurrent()
        assertTrue(vm.uiState.value.searchFailed)

        vm.dismissError()

        assertEquals(null, vm.uiState.value.errorMessage)
        assertFalse(vm.uiState.value.searchFailed)
    }

    // runCurrent, not advanceUntilIdle: ParseBookUseCase/download run on the real Dispatchers.IO,
    // which virtual time cannot drive (same reasoning as HomeImportLoadingTest).
    private fun TestScope.awaitReal(condition: () -> Boolean) {
        val deadline = System.nanoTime() + 10_000_000_000L
        while (System.nanoTime() < deadline) {
            runCurrent()
            if (condition()) return
            Thread.sleep(10)
        }
        error("Timed out waiting for condition")
    }
}

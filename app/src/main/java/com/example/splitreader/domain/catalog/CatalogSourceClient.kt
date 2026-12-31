package com.example.splitreader.domain.catalog

import android.net.Uri
import com.example.splitreader.domain.model.CatalogBook
import com.example.splitreader.domain.model.CatalogPage
import com.example.splitreader.domain.model.CatalogSource

/**
 * Discovery for a single catalog [source]. Implementations own the source's networking
 * and parsing; the catalog repository implementation routes to them by source. Mirrors the
 * [com.example.splitreader.domain.translator.TranslationProviderApi] multibinding.
 */
interface CatalogSourceClient {
    val source: CatalogSource

    /** Searches the source. Blank [query] yields a default listing (popular / newest). [page] is 1-based. */
    suspend fun search(query: String, page: Int): CatalogPage

    /**
     * The `file://` [Uri] a download of [book] uses, or an earlier version's used — computed from its
     * deterministic id, without touching the network or the filesystem. Lets a caller learn a catalog book's library
     * identity (e.g. to check [com.example.splitreader.domain.usecase.AddBookToLibraryUseCase.canAddNew])
     * before downloading it.
     */
    fun localUriFor(book: CatalogBook): Uri
}

/**
 * A source whose books the app downloads. A source the reader gets books from in the browser
 * ([CatalogSource.opensInBrowser]) has no such client, so no code path can ask it for a file.
 */
interface CatalogDownloadClient : CatalogSourceClient {

    /**
     * Downloads [book]'s EPUB into app-private storage and returns a `file://` [Uri] ready for the
     * parser. Idempotent: returns the existing file if already downloaded. An answer that is no
     * EPUB is a [CatalogNotABookException] and leaves no file.
     */
    suspend fun downloadEpub(book: CatalogBook): Uri
}

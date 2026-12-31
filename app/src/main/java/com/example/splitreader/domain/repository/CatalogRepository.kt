package com.example.splitreader.domain.repository

import android.net.Uri
import com.example.splitreader.domain.model.CatalogBook
import com.example.splitreader.domain.model.CatalogPage
import com.example.splitreader.domain.model.CatalogSource

/** Discovery + download of free public-domain books for the in-app catalog. */
interface CatalogRepository {

    /** Searches [source]. Blank [query] yields the source's default listing. [page] is 1-based. */
    suspend fun search(query: String, source: CatalogSource, page: Int): CatalogPage

    /**
     * Downloads [book]'s EPUB into app-private storage and returns a `file://` [Uri] ready to
     * hand to the parser. Idempotent: returns the existing file if already downloaded. Only for a
     * book with an `epubUrl`: a book of a source without downloads is an error.
     */
    suspend fun downloadEpub(book: CatalogBook): Uri

    /**
     * The `file://` [Uri] a download of [book] uses, or an earlier version's used — computed from its
     * deterministic id, without touching the network or the filesystem.
     */
    fun localUriFor(book: CatalogBook): Uri
}

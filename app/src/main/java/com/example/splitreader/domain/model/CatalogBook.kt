package com.example.splitreader.domain.model

/**
 * A free public-domain book discoverable in the catalog. Only books with a DRM-free EPUB are
 * surfaced. A book has exactly one of: [epubUrl], the file the app downloads (it flows through the
 * existing EpubParser), or [pageUrl], the book's own page the reader opens in the browser to get the
 * file there (Standard Ebooks answers an app's download with a human check).
 *
 * [id] is the source-local stable identifier: a numeric ebook id for Project Gutenberg (e.g. "1661")
 * or an author/title slug for Standard Ebooks (e.g. "charles-dickens/a-christmas-carol"). It is
 * unique only within a [source], so list keys and download paths combine the two.
 */
data class CatalogBook(
    val source: CatalogSource,
    val id: String,
    val title: String,
    val author: String,
    val languages: List<String>,
    val coverUrl: String?,
    val epubUrl: String? = null,
    val pageUrl: String? = null,
) {
    init {
        require((epubUrl == null) != (pageUrl == null)) { "A catalog book has either a file or a page" }
    }
}

/** One page of catalog results, with a flag for whether further pages exist. */
data class CatalogPage(
    val books: List<CatalogBook>,
    val hasNext: Boolean,
)

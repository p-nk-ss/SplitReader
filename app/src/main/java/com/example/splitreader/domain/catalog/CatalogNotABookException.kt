package com.example.splitreader.domain.catalog

import java.io.IOException

/**
 * A catalog answered a book download with something that is no ZIP, so no EPUB: a login, donation or
 * human-check page sent with a 2xx. Nothing of it is kept, and it is not a crash report.
 */
class CatalogNotABookException :
    IOException("The catalog sent a web page instead of the book. Try again later.")

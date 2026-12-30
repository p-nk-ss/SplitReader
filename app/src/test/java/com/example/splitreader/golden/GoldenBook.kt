package com.example.splitreader.golden

import com.google.gson.GsonBuilder

/**
 * One parsed book as written to `golden/<file>.json` — a contract read by the iOS port's tests, so the
 * field names and their declaration order (= the JSON key order) must not change.
 * An unparseable book is `{ "file", "fails": true }` only; every other field is then null and not written.
 */
data class GoldenBook(
    val file: String,
    val fails: Boolean,
    val title: String? = null,
    val author: String? = null,
    val synopsis: String? = null,
    val hasCover: Boolean? = null,
    /** SHA-256 (lowercase hex) of the cover file's bytes when [hasCover] is true, else null. */
    val coverSha256: String? = null,
    val chapters: List<GoldenChapter>? = null,
) {
    fun toJson(): String {
        if (fails) return "{\n  \"file\": ${gson.toJson(file)},\n  \"fails\": true\n}\n"
        return gson.toJson(this).replace("\r\n", "\n").trimEnd('\n') + "\n"
    }

    companion object {
        private val gson = GsonBuilder().setPrettyPrinting().disableHtmlEscaping().serializeNulls().create()

        fun fromJson(json: String): GoldenBook = gson.fromJson(json, GoldenBook::class.java)
    }
}

data class GoldenChapter(
    val index: Int,
    val title: String,
    val epigraphCount: Int,
    val paragraphs: List<String>,
    val images: List<GoldenImage>,
)

/** An image is identified by the SHA-256 of the written file's bytes, never by its (platform-specific) path. */
data class GoldenImage(
    val anchorParagraph: Int,
    val sha256: String,
)

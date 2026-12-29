package com.example.splitreader.domain.parser.fb2

import com.example.splitreader.domain.model.EarlierLayout

/** Pure result of parsing an FB2 event stream; the Android adapter turns this into a Book. */
data class Fb2Document(
    val title: String,
    val author: String,
    val annotation: String,
    val chapters: List<Fb2ChapterData>,
    val coverBinaryId: String?,
    val coverPath: String?,              // the cover binary's saved file path (independent of binaries below)
    val binaries: Map<String, String>,   // inline-image binary id -> saved image path (written during parsing)
    val earlier: EarlierLayout,          // where versionCode 32 had the paragraphs
)

data class Fb2ChapterData(
    val index: Int,
    val title: String,
    val paragraphs: List<String>,
    val epigraphCount: Int,              // the epigraph paragraphs before the first other text
    val imageRefs: List<Pair<Int, String>>,  // (final anchor into paragraphs, binary id)
)

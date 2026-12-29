package com.example.splitreader.domain.model

/**
 * In whose numbers a saved (chapter, paragraph) is. The parsers of this version number the
 * paragraphs of many books otherwise than those of versionCode 32 did ([EarlierLayout]), so whatever
 * stores such numbers also stores which of the two they are -- in the same write, always.
 */
object BookLayout {
    /** As versionCode 32 numbered them. What a store without a mark holds: nothing marked them then. */
    const val V32 = 0

    /** As the parsers do today. */
    const val TODAY = 1
}

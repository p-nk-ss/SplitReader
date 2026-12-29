package com.example.splitreader.fakes

import com.example.splitreader.domain.model.BookLayout
import com.example.splitreader.domain.model.CarriedPlace
import com.example.splitreader.domain.model.Language
import com.example.splitreader.domain.model.ReadingAppearance
import com.example.splitreader.domain.model.ReadingPosition
import com.example.splitreader.domain.model.TranslationProvider
import com.example.splitreader.domain.repository.ReadingPreferences
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.update

/**
 * Records the provider, target language, appearance, positions and excerpts the caller writes;
 * every other preference is a constant. The target defaults to RUSSIAN so a reader that detects
 * ENGLISH keeps it (the VM swaps the target only when it equals the detected language).
 * When [log] is given, every provider write appends `"select <PROVIDER>"` to it.
 */
internal class FakeReadingPreferences(
    @Volatile var provider: TranslationProvider? = TranslationProvider.QUICK_TRANSLATE,
    private val log: MutableList<String>? = null,
) : ReadingPreferences {
    @get:JvmName("storedTargetLanguage") var targetLanguage = Language.RUSSIAN
    val positions = mutableMapOf<String, ReadingPosition>()
    val excerpts = mutableMapOf<String, String>()

    /** Every book [forgetBook] was called for, in order. */
    val forgotten = mutableListOf<String>()
    override fun saveReadingPosition(bookUri: String, position: ReadingPosition) {
        positions[bookUri] = position
        layouts[bookUri] = BookLayout.TODAY
    }

    /** In whose numbers each place is; a test that seeds [positions] alone seeds one of versionCode 32. */
    val layouts = mutableMapOf<String, Int>()
    /** Thrown by [carryPlaceOver] once it has converted: a commit() that fails keeps the new place in memory. */
    var failCarry: Throwable? = null
    override fun carryPlaceOver(bookUri: String, convert: (ReadingPosition) -> CarriedPlace) {
        if ((layouts[bookUri] ?: BookLayout.V32) >= BookLayout.TODAY) return
        positions[bookUri]?.let(convert)?.let {
            positions[bookUri] = it.position
            progress[bookUri] = it.progress
        }
        layouts[bookUri] = BookLayout.TODAY
        failCarry?.let { throw it }
    }
    override fun getReadingPosition(bookUri: String) = positions[bookUri] ?: ReadingPosition.START
    override fun saveExcerpt(bookUri: String, text: String) {
        excerpts[bookUri] = text
    }
    override fun getExcerpt(bookUri: String): String? = excerpts[bookUri]
    val progress = mutableMapOf<String, Float>()
    override fun saveProgress(bookUri: String, progress: Float) { this.progress[bookUri] = progress }
    override fun getProgress(bookUri: String): Float? = progress[bookUri]
    val finished = mutableSetOf<String>()
    override fun markFinished(bookUri: String) { finished += bookUri }
    override fun isFinished(bookUri: String) = bookUri in finished
    /** The thread each copyBook/forgetBook ran on; with [log], each also appends `"prefs copy <from> <to>"` / `"prefs forget <uri>"`. */
    val bookThreads = java.util.Collections.synchronizedList(mutableListOf<String>())
    override fun forgetBook(bookUri: String) {
        log?.add("prefs forget $bookUri"); bookThreads += Thread.currentThread().name
        forgotten += bookUri
        positions.remove(bookUri); excerpts.remove(bookUri); progress.remove(bookUri)
        finished.remove(bookUri); layouts.remove(bookUri); sourceLanguages.remove(bookUri)
    }
    override fun copyBook(from: String, to: String) {
        log?.add("prefs copy $from $to"); bookThreads += Thread.currentThread().name
        fun <V> MutableMap<String, V>.copy() { val v = get(from); if (v != null) put(to, v) else remove(to) }
        positions.copy(); excerpts.copy(); progress.copy(); sourceLanguages.copy(); layouts.copy()
        if (from in finished) finished += to else finished -= to
    }
    /** A stored choice the app no longer has (e.g. "LIBRE_TRANSLATE"); [getTranslatorProvider] is then null. */
    var retiredProvider: String? = null
    override fun retiredTranslatorProvider(): String? = retiredProvider
    override fun clearTranslatorProvider() {
        log?.add("clear provider")
        provider = null
        retiredProvider = null
    }
    var notice: String? = null
    override fun getTranslatorNotice(): String? = notice
    override fun setTranslatorNotice(text: String?) { notice = text }
    val sourceLanguages = mutableMapOf<String, Language>()
    override fun getSourceLanguage(bookUri: String): Language? = sourceLanguages[bookUri]
    override fun saveSourceLanguage(bookUri: String, language: Language?) {
        if (language == null) sourceLanguages.remove(bookUri) else sourceLanguages[bookUri] = language
    }
    override fun saveTargetLanguage(language: Language) {
        targetLanguage = language
    }
    override fun getTargetLanguage() = targetLanguage
    override fun savePortraitHintDismissed(dismissed: Boolean) = Unit
    override fun getPortraitHintDismissed() = true
    override fun setTranslatorProvider(provider: TranslationProvider) {
        log?.add("select $provider")
        this.provider = provider
    }
    override fun getTranslatorProvider() = provider
    override fun saveTtsRate(rate: Float) = Unit
    override fun getTtsRate() = 1f
    override fun saveTtsPitch(pitch: Float) = Unit
    override fun getTtsPitch() = 1f

    private val _appearance = MutableStateFlow(ReadingAppearance.defaults(false))
    override val appearance: StateFlow<ReadingAppearance> = _appearance

    val appearanceUpdates = mutableListOf<ReadingAppearance>()

    override fun updateAppearance(transform: (ReadingAppearance) -> ReadingAppearance) {
        _appearance.update { transform(it).sanitized() }
        appearanceUpdates += _appearance.value
    }
}

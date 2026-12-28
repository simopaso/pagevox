package fi.paso.pagevox.shared

import fi.paso.pagevox.APPLY_READER_JS
import fi.paso.pagevox.CLEAR_HIGHLIGHT_JS
import fi.paso.pagevox.PageBlock
import fi.paso.pagevox.REMOVE_READER_JS
import fi.paso.pagevox.extractTextJs
import fi.paso.pagevox.highlightSentenceJs
import fi.paso.pagevox.tapDetectionJs
import fi.paso.pagevox.SavedPlace
import fi.paso.pagevox.anchorFor
import fi.paso.pagevox.buildNarration
import fi.paso.pagevox.locateIn
import fi.paso.pagevox.rewindAfterBreak

// What the iPhone app calls. The shared files keep their Android declarations
// internal, and internal isn't visible from Swift, so this is the public face:
// plain lists and numbers, which Swift sees as arrays.

/** A page's sentence set; see PageNarration in NarrationText.kt. */
class Narration(
    /** Verbatim page text: what is shown, highlighted and matched against taps. */
    val display: List<String>,
    /** The same sentences cleaned for speech, at the same indices. */
    val spoken: List<String>,
    /** Indices in [display] where a section (an h1–h6 block) starts. */
    val sectionStarts: List<Int>,
    val sectionTitles: List<String>,
)

// Not named PageVoxCore like the framework: in Swift a type named after its own
// module shadows the module, and PageVoxCore.x stops resolving.
object TextCore {
    /** The sentence set for a page from its extracted blocks, as Android builds it. */
    fun narrate(texts: List<String>, tags: List<String>, language: String?): Narration {
        val blocks = texts.indices.map { PageBlock(texts[it], tags.getOrElse(it) { "" }) }
        val n = buildNarration(blocks, language?.takeIf { it.isNotBlank() })
        return Narration(n.display, n.spoken, n.sectionStarts, n.sectionTitles)
    }

    /** The start of [sentence] that a saved position remembers it by. */
    fun anchor(sentence: String): String = anchorFor(sentence)

    /** Where a saved place is in [sentences], which may have been renumbered. */
    fun locate(index: Int, anchor: String, sentenceCount: Int, sentences: List<String>): Int =
        SavedPlace(index, anchor, sentenceCount).locateIn(sentences)

    /** Where to start after a break of [breakMs]: a couple of sentences back. */
    fun rewind(index: Int, breakMs: Long, sectionStarts: List<Int>): Int =
        rewindAfterBreak(index, breakMs, sectionStarts)

    /** [texts] as the voice should say them, with the user's pronunciation list
     *  ([words] and what to say for each, at the same indices) applied. */
    fun pronounce(texts: List<String>, words: List<String>, sayAs: List<String>): List<String> {
        val pronouncer = Pronouncer(words, sayAs)
        return if (pronouncer.isEmpty) texts else texts.map(pronouncer::apply)
    }

    /** The series among a library's addresses; see Series.kt. */
    fun series(urls: List<String>): List<SeriesGroup> = groupSeries(urls)

    /** Where one address sits in a series, or null. */
    fun seriesPlace(url: String): SeriesPlace? = seriesPlaceOf(url)

    /** A name for a series from its parts' page titles. */
    fun seriesTitle(titles: List<String>): String = seriesTitleOf(titles)

    // The page scripts, from PageScriptSources.kt.

    /** Returns JSON {lang, texts, tags, image, next} as a string. */
    fun extractScript(readerMode: Boolean): String = extractTextJs(readerMode)

    /** The page text from the tapped character on. Coordinates are in device
     *  pixels (the script divides by devicePixelRatio). */
    fun tapScript(pxX: Float, pxY: Float): String = tapDetectionJs(pxX, pxY)

    /** [sentenceJson] is the sentence as a JSON string literal, quotes included. */
    fun highlightScript(sentenceJson: String): String = highlightSentenceJs(sentenceJson)

    val clearHighlightScript: String get() = CLEAR_HIGHLIGHT_JS
    val applyReaderScript: String get() = APPLY_READER_JS
    val removeReaderScript: String get() = REMOVE_READER_JS
}

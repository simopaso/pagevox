package fi.paso.pagevox.shared

// "Say this as that": the user's own list for names and words a voice gets wrong.
// It changes only the text handed to the voice. What is shown, highlighted and
// matched against taps is the page's own text, as with the rest of the narration
// clean-up (NarrationText.kt), so follow-along and tap-to-read never notice.

/** One entry of the list, ready to match. */
private class Rule(val word: String, val sayAs: String, val exactCase: Boolean) {
    val startsInWord = word.first().isLetterOrDigit()
    val endsInWord = word.last().isLetterOrDigit()
}

/**
 * A compiled pronunciation list.
 *
 * A word is replaced only where it stands alone: "read" does not touch "reader"
 * or "bread". An entry typed in small letters matches any case ("gif" also "GIF"
 * and "Gif"); one with a capital in it matches exactly as typed, so "US" can be
 * "United States" without changing every "us". Where two entries match at the
 * same place, the longer wins ("New York Times" before "New York").
 */
class Pronouncer(words: List<String>, sayAs: List<String>) {
    private val byFirst = HashMap<Char, MutableList<Rule>>()

    init {
        for (i in words.indices) {
            val word = words[i].trim()
            if (word.isEmpty()) continue
            val rule = Rule(word, sayAs.getOrElse(i) { "" }.trim(), word.any { it.isUpperCase() })
            byFirst.getOrPut(word.first().lowercaseChar()) { mutableListOf() }.add(rule)
        }
        for (list in byFirst.values) list.sortByDescending { it.word.length }
    }

    val isEmpty: Boolean get() = byFirst.isEmpty()

    fun apply(text: String): String {
        if (byFirst.isEmpty()) return text
        var out: StringBuilder? = null
        var i = 0
        while (i < text.length) {
            val hit = byFirst[text[i].lowercaseChar()]?.firstOrNull { matches(it, text, i) }
            if (hit == null) {
                out?.append(text[i])
                i++
                continue
            }
            // Built only once something is replaced: most sentences have nothing.
            val sb = out ?: StringBuilder(text.length + 16).appendRange(text, 0, i).also { out = it }
            // "5°" as "5 degrees", not "5degrees": words don't run into their
            // neighbours where a symbol stood between them.
            val say = hit.sayAs
            i += hit.word.length
            if (say.isEmpty()) continue
            if (say.first().isLetterOrDigit() && sb.isNotEmpty() && sb.last().isLetterOrDigit()) sb.append(' ')
            sb.append(say)
            if (say.last().isLetterOrDigit() && i < text.length && text[i].isLetterOrDigit()) sb.append(' ')
        }
        val result = out?.toString() ?: return text
        // A sentence the list would empty is left as it was: a voice handed
        // nothing to say has been seen to stall.
        return if (result.any { it.isLetterOrDigit() }) result else text
    }

    private fun matches(rule: Rule, text: String, at: Int): Boolean {
        val end = at + rule.word.length
        if (end > text.length) return false
        if (rule.startsInWord && at > 0 && text[at - 1].isLetterOrDigit()) return false
        if (rule.endsInWord && end < text.length && text[end].isLetterOrDigit()) return false
        return text.regionMatches(at, rule.word, 0, rule.word.length, ignoreCase = !rule.exactCase)
    }
}

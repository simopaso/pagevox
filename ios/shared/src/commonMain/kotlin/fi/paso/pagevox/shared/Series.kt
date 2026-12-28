package fi.paso.pagevox.shared

// Which pages in the library are parts of one story. Only the iPhone app has a
// series shelf so far, but the rules are plain text work, and here they can be
// unit-tested on a PC (ios/shared, jvmTest), which the Swift code can't be.
//
// There is nothing on a page that says "I am chapter 7 of this": the address is
// what stories have in common. Parts of one story differ in one small number
// (chapter-7, part-07.html, /s/123/7/title, ?chapter=7), and text files of one
// story sit in one folder. A long number is an article's or a story's id, not a
// part, and is left alone: that is what keeps a news site's articles from
// becoming one "series".

/** Where a page sits in a run of numbered pages. */
class SeriesPlace(
    /** The same for every part: the address with the part's number taken out. */
    val key: String,
    /** The part's number, or -1 for a text file with none in its name. */
    val number: Int,
    /** The address of the part after this one by number; empty without a number. */
    val nextUrl: String,
)

/** Pages that are parts of one story, in reading order. */
class SeriesGroup(
    val key: String,
    /** Indices into the list that was grouped. */
    val members: List<Int>,
    /** Each member's part number, or -1. Same length as [members]. */
    val numbers: List<Int>,
)

private const val MAX_PART_DIGITS = 4
private val CHAPTER_PARAMS = setOf("chapter", "chap", "ch", "part", "page", "episode", "ep")
private val TEXT_EXTENSIONS = setOf("txt", "text", "md")

private class UrlParts(val scheme: String, val host: String, val path: String, val query: String)

private fun splitUrl(url: String): UrlParts? {
    val t = url.trim()
    val at = t.indexOf("://")
    if (at <= 0) return null
    val scheme = t.substring(0, at).lowercase()
    if (scheme != "http" && scheme != "https") return null
    var rest = t.substring(at + 3)
    val hash = rest.indexOf('#')
    if (hash >= 0) rest = rest.substring(0, hash)
    val q = rest.indexOf('?')
    val query = if (q >= 0) rest.substring(q + 1) else ""
    if (q >= 0) rest = rest.substring(0, q)
    val slash = rest.indexOf('/')
    val host = (if (slash >= 0) rest.substring(0, slash) else rest).lowercase()
    if (host.isEmpty()) return null
    return UrlParts(scheme, host, if (slash >= 0) rest.substring(slash) else "", query)
}

private fun isDigit(c: Char) = c in '0'..'9'

private fun isPartNumber(s: String) = s.isNotEmpty() && s.length <= MAX_PART_DIGITS && s.all(::isDigit)

/** "07" -> "08", "9" -> "10": the next part, written as wide as this one. */
private fun bump(digits: String) = (digits.toInt() + 1).toString().padStart(digits.length, '0')

/** The last run of digits in [s] as a range, or null. */
private fun lastDigitRun(s: String): IntRange? {
    var end = s.length - 1
    while (end >= 0 && !isDigit(s[end])) end--
    if (end < 0) return null
    var start = end
    while (start > 0 && isDigit(s[start - 1])) start--
    return start..end
}

/** A file name without its extension: "part-2.html" -> "part-2". */
private fun stemLength(name: String): Int {
    val dot = name.lastIndexOf('.')
    if (dot <= 0) return name.length
    val ext = name.substring(dot + 1)
    val isExtension = ext.length in 1..5 && ext.all { it.isLetterOrDigit() } && ext.any { it.isLetter() }
    return if (isExtension) dot else name.length
}

/** The same page whatever the scheme, a trailing slash or a fragment. */
private fun plainKey(p: UrlParts): String =
    "https://" + p.host + p.path.trimEnd('/') + (if (p.query.isEmpty()) "" else "?" + p.query)

/** Where [url] sits in a series, or null when nothing in it looks like a part's number. */
fun seriesPlaceOf(url: String): SeriesPlace? {
    val p = splitUrl(url) ?: return null
    val site = "https://" + p.host
    val origin = p.scheme + "://" + p.host

    // ?chapter=7: said outright.
    if (p.query.isNotEmpty()) {
        val params = p.query.split('&')
        for ((i, param) in params.withIndex()) {
            val eq = param.indexOf('=')
            if (eq <= 0) continue
            val value = param.substring(eq + 1)
            if (param.substring(0, eq).lowercase() !in CHAPTER_PARAMS || !isPartNumber(value)) continue
            fun queryWith(v: String) =
                params.toMutableList().also { it[i] = param.substring(0, eq + 1) + v }.joinToString("&")
            return SeriesPlace(site + p.path.trimEnd('/') + "?" + queryWith("#"), value.toInt(),
                               origin + p.path + "?" + queryWith(bump(value)))
        }
    }

    val segments = p.path.split('/').filter { it.isNotEmpty() }
    if (segments.isEmpty()) return null
    val tail = (if (p.path.endsWith("/")) "/" else "") + (if (p.query.isEmpty()) "" else "?" + p.query)
    val keyTail = if (p.query.isEmpty()) "" else "?" + p.query
    val last = segments.last()
    val stem = last.substring(0, stemLength(last))
    val extension = last.substring(stem.length).removePrefix(".").lowercase()
    val run = lastDigitRun(stem)
    val numbered = run != null && run.last - run.first < MAX_PART_DIGITS

    fun pathWith(index: Int, segment: String) =
        "/" + segments.toMutableList().also { it[index] = segment }.joinToString("/")

    // Text files of one story share a folder, numbered or not.
    if (extension in TEXT_EXTENSIONS) {
        val folder = site + "/" + segments.dropLast(1).joinToString("/")
        if (run == null || !numbered) return SeriesPlace("$folder/*", -1, "")
        val digits = stem.substring(run)
        return SeriesPlace("$folder/*", digits.toInt(),
                           origin + pathWith(segments.size - 1, last.replaceRange(run, bump(digits))) + tail)
    }
    if (run != null) {
        // A long number is an id: the page is one of a kind as far as its address says.
        if (!numbered) return null
        val digits = stem.substring(run)
        return SeriesPlace(site + pathWith(segments.size - 1, last.replaceRange(run, "#")) + keyTail, digits.toInt(),
                           origin + pathWith(segments.size - 1, last.replaceRange(run, bump(digits))) + tail)
    }
    // /story/123/7/the-title: the number is a segment of its own before the name.
    if (segments.size >= 2 && isPartNumber(segments[segments.size - 2])) {
        val digits = segments[segments.size - 2]
        return SeriesPlace(site + pathWith(segments.size - 2, "#") + keyTail, digits.toInt(),
                           origin + pathWith(segments.size - 2, bump(digits)) + tail)
    }
    return null
}

/**
 * The addresses a series' first part may have when it carries no number, as many
 * sites do it: "the-story", then "the-story-2".
 */
private fun firstPartKeys(key: String): List<String> {
    val q = key.indexOf('?')
    val path = if (q >= 0) key.substring(0, q) else key
    val query = if (q >= 0) key.substring(q) else ""
    val at = path.indexOf('#')
    if (at < 0) return emptyList()
    val before = path.substring(0, at)
    val after = path.substring(at + 1)
    // A segment of its own goes whole.
    if (before.endsWith("/") && (after.isEmpty() || after.startsWith("/"))) {
        return listOf((before.trimEnd('/') + after).trimEnd('/') + query)
    }
    val bare = before.trimEnd { !it.isLetterOrDigit() && it != '/' }
    val out = mutableListOf((bare + after).trimEnd('/') + query)
    for (word in listOf("chapter", "part", "page", "ch", "p")) {
        if (bare.lowercase().endsWith(word)) {
            val shorter = bare.substring(0, bare.length - word.length).trimEnd { !it.isLetterOrDigit() && it != '/' }
            if (shorter.isNotEmpty() && !shorter.endsWith("/")) out.add((shorter + after).trimEnd('/') + query)
        }
    }
    return out
}

/** Digit runs compare by value: "ch2" before "ch10". */
private fun naturalCompare(a: String, b: String): Int {
    var i = 0
    var j = 0
    while (i < a.length && j < b.length) {
        if (isDigit(a[i]) && isDigit(b[j])) {
            var ie = i
            while (ie < a.length && isDigit(a[ie])) ie++
            var je = j
            while (je < b.length && isDigit(b[je])) je++
            val x = a.substring(i, ie).trimStart('0')
            val y = b.substring(j, je).trimStart('0')
            if (x.length != y.length) return x.length - y.length
            val c = x.compareTo(y)
            if (c != 0) return c
            i = ie
            j = je
        } else {
            val c = a[i].lowercaseChar().compareTo(b[j].lowercaseChar())
            if (c != 0) return c
            i++
            j++
        }
    }
    return (a.length - i) - (b.length - j)
}

/**
 * The series among [urls]: every run of two or more parts, in the order their
 * first member appears (a library's newest first), each with its parts in reading
 * order.
 */
fun groupSeries(urls: List<String>): List<SeriesGroup> {
    val places = urls.map(::seriesPlaceOf)
    val byKey = LinkedHashMap<String, MutableList<Int>>()
    places.forEachIndexed { i, place -> if (place != null) byKey.getOrPut(place.key) { mutableListOf() }.add(i) }
    val unnumbered = HashMap<String, Int>()
    urls.forEachIndexed { i, url ->
        if (places[i] == null) {
            val plain = splitUrl(url)?.let(::plainKey)
            if (plain != null && plain !in unnumbered) unnumbered[plain] = i
        }
    }
    val out = mutableListOf<SeriesGroup>()
    for ((key, indices) in byKey) {
        val isFolder = key.endsWith("/*")
        var members = indices.map { it to places[it]!!.number }
        if (!isFolder) {
            // One entry per part: the first is the most recent.
            members = members.distinctBy { it.second }
            if (members.none { it.second <= 1 }) {
                val first = firstPartKeys(key).firstNotNullOfOrNull { unnumbered[it] }
                if (first != null) members = members + (first to 1)
            }
        }
        if (members.size < 2) continue
        val sorted = if (isFolder) {
            members.sortedWith { a, b -> naturalCompare(urls[a.first], urls[b.first]) }
        } else {
            members.sortedBy { it.second }
        }
        out.add(SeriesGroup(key, sorted.map { it.first }, sorted.map { it.second }))
    }
    return out
}

private val FILLER_WORDS = setOf(
    "chapter", "chapters", "part", "parts", "ch", "pt", "page", "episode", "book", "vol", "volume",
    "osa", "luku", "kapitel", "del", "teil", "chapitre", "partie",
)

private fun isSeparator(c: Char) = !c.isLetterOrDigit()

/** [s] without trailing punctuation, part numbers and words like "Chapter". */
private fun trimSeriesEnd(s: String): String {
    var t = s
    while (true) {
        val before = t
        t = t.trimEnd { isSeparator(it) || isDigit(it) }
        val word = t.takeLastWhile { it.isLetter() }
        if (word.isNotEmpty() && word.lowercase() in FILLER_WORDS) {
            t = t.substring(0, t.length - word.length)
        }
        if (t == before) return t
    }
}

private fun trimSeriesStart(s: String): String {
    var t = s
    while (true) {
        val before = t
        t = t.trimStart { isSeparator(it) || isDigit(it) }
        val word = t.takeWhile { it.isLetter() }
        if (word.isNotEmpty() && word.lowercase() in FILLER_WORDS) {
            t = t.substring(word.length)
        }
        if (t == before) return t
    }
}

/**
 * A name for a series from its parts' page titles: what they all start with, or
 * failing that what they all end with ("Chapter 3 - The Story"), without the
 * part's own number and words. The first title when they share nothing.
 */
fun seriesTitleOf(titles: List<String>): String {
    val clean = titles.map { it.trim() }.filter { it.isNotEmpty() }
    if (clean.isEmpty()) return ""
    if (clean.size == 1) return trimSeriesEnd(clean[0]).ifEmpty { clean[0] }

    var prefix = clean[0]
    for (t in clean.drop(1)) prefix = prefix.commonPrefixWith(t, ignoreCase = true)
    // Not from the middle of a word or a number: "Story 1" and "Story 10".
    val cutsWord = prefix.isNotEmpty() && prefix.last().isLetterOrDigit() &&
        clean.any { it.length > prefix.length && it[prefix.length].isLetterOrDigit() }
    if (cutsWord) prefix = prefix.dropLastWhile { it.isLetterOrDigit() }
    val head = trimSeriesEnd(prefix)
    if (head.length >= 3) return head

    var suffix = clean[0]
    for (t in clean.drop(1)) suffix = suffix.commonSuffixWith(t, ignoreCase = true)
    val cutsStart = suffix.isNotEmpty() && suffix.first().isLetterOrDigit() &&
        clean.any { it.length > suffix.length && it[it.length - suffix.length - 1].isLetterOrDigit() }
    if (cutsStart) suffix = suffix.dropWhile { it.isLetterOrDigit() }
    val tail = trimSeriesStart(suffix).trim()
    return if (tail.length >= 3) tail else clean[0]
}

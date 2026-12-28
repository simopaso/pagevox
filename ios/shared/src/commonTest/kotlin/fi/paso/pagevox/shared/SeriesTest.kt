package fi.paso.pagevox.shared

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

class SeriesTest {
    @Test
    fun aNumberAtTheEndOfTheNameIsThePart() {
        val p = seriesPlaceOf("https://example.com/stories/the-long-road-7")!!
        assertEquals("https://example.com/stories/the-long-road-#", p.key)
        assertEquals(7, p.number)
        assertEquals("https://example.com/stories/the-long-road-8", p.nextUrl)
    }

    @Test
    fun paddingAndExtensionAreKept() {
        val p = seriesPlaceOf("http://Example.com/a/part-09.html?x=1#top")!!
        assertEquals("https://example.com/a/part-#.html?x=1", p.key)
        assertEquals(9, p.number)
        assertEquals("http://example.com/a/part-10.html?x=1", p.nextUrl)
    }

    @Test
    fun anExtensionWithDigitsIsNotThePart() {
        assertNull(seriesPlaceOf("https://example.com/talks/keynote.mp4"))
    }

    @Test
    fun aLongNumberIsAnIdNotAPart() {
        assertNull(seriesPlaceOf("https://news.example.com/a/74-20112345"))
        assertNull(seriesPlaceOf("https://example.com/article/123456"))
    }

    @Test
    fun aNumberSegmentBeforeTheNameIsThePart() {
        val p = seriesPlaceOf("https://example.com/s/123/4/The-Title")!!
        assertEquals("https://example.com/s/123/#/The-Title", p.key)
        assertEquals(4, p.number)
        assertEquals("https://example.com/s/123/5/The-Title", p.nextUrl)
    }

    @Test
    fun aChapterParameterIsThePart() {
        val p = seriesPlaceOf("https://example.com/view.php?sid=991234&chapter=3")!!
        assertEquals("https://example.com/view.php?sid=991234&chapter=#", p.key)
        assertEquals(3, p.number)
        assertEquals("https://example.com/view.php?sid=991234&chapter=4", p.nextUrl)
    }

    @Test
    fun textFilesShareTheirFolder() {
        val a = seriesPlaceOf("https://example.com/books/dune/intro.txt")!!
        val b = seriesPlaceOf("https://example.com/books/dune/chapter-2.txt")!!
        assertEquals(a.key, b.key)
        assertEquals(-1, a.number)
        assertEquals("", a.nextUrl)
        assertEquals(2, b.number)
        assertEquals("https://example.com/books/dune/chapter-3.txt", b.nextUrl)
    }

    @Test
    fun pagesWithoutANumberAreNotInASeries() {
        assertNull(seriesPlaceOf("https://example.com/"))
        assertNull(seriesPlaceOf("https://example.com/about/team"))
        assertNull(seriesPlaceOf("file:///manual.html"))
        assertNull(seriesPlaceOf("not an address"))
    }

    @Test
    fun partsAreGroupedAndPutInReadingOrder() {
        val urls = listOf(
            "https://example.com/stories/road-12",      // newest first, as a library has them
            "https://example.com/news/today",
            "https://example.com/stories/road-2",
            "https://other.example/tale/part-1.html",
            "https://example.com/stories/road-10",
            "https://other.example/tale/part-2.html",
        )
        val groups = groupSeries(urls)
        assertEquals(2, groups.size)
        assertEquals(listOf(2, 4, 0), groups[0].members)
        assertEquals(listOf(2, 10, 12), groups[0].numbers)
        assertEquals(listOf(3, 5), groups[1].members)
    }

    @Test
    fun onePartAloneIsNotASeries() {
        assertTrue(groupSeries(listOf("https://example.com/stories/road-12", "https://example.com/x")).isEmpty())
    }

    @Test
    fun aFirstPartWithoutANumberJoinsItsSeries() {
        val urls = listOf(
            "https://example.com/stories/road-2",
            "https://example.com/stories/road",
            "https://example.com/stories/river",
        )
        val groups = groupSeries(urls)
        assertEquals(1, groups.size)
        assertEquals(listOf(1, 0), groups[0].members)
        assertEquals(listOf(1, 2), groups[0].numbers)
    }

    @Test
    fun aFirstPartIsFoundBehindAWordAndAnExtension() {
        val groups = groupSeries(listOf("https://example.com/road-part-2.html", "https://example.com/road.html"))
        assertEquals(1, groups.size)
        assertEquals(listOf(1, 0), groups[0].members)
    }

    @Test
    fun theSamePartTwiceCountsOnce() {
        val groups = groupSeries(listOf(
            "https://example.com/road-2", "http://example.com/road-2/", "https://example.com/road-3"))
        assertEquals(listOf(0, 2), groups[0].members)
    }

    @Test
    fun textFilesGoInTheOrderOfTheirNames() {
        val urls = listOf(
            "https://example.com/dune/ch10.txt", "https://example.com/dune/ch2.txt",
            "https://example.com/dune/intro.txt", "https://example.com/dune/ch1.txt",
        )
        assertEquals(listOf(3, 1, 0, 2), groupSeries(urls)[0].members)
    }

    @Test
    fun aSeriesIsNamedByWhatItsTitlesShare() {
        assertEquals("The Long Road", seriesTitleOf(listOf("The Long Road - Chapter 12", "The Long Road - Chapter 2")))
        assertEquals("Story", seriesTitleOf(listOf("Story 1", "Story 10")))
        assertEquals("The Long Road | Site", seriesTitleOf(listOf("Chapter 3: The Long Road | Site", "Chapter 12: The Long Road | Site")))
        assertEquals("Alpha", seriesTitleOf(listOf("Alpha", "Beta")))
        assertEquals("Part 1", seriesTitleOf(listOf("Part 1", "Part 2")))
        assertEquals("", seriesTitleOf(emptyList()))
    }

    @Test
    fun fileNameTitlesGiveTheirSharedStart() {
        assertEquals("the-long-road", seriesTitleOf(listOf("the-long-road-2.txt", "the-long-road-3.txt")))
    }
}

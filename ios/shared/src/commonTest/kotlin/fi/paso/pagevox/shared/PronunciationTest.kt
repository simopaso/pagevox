package fi.paso.pagevox.shared

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertSame

class PronunciationTest {
    private fun say(text: String, vararg rules: Pair<String, String>) =
        Pronouncer(rules.map { it.first }, rules.map { it.second }).apply(text)

    @Test
    fun aWordIsReplacedOnlyWhereItStandsAlone() {
        assertEquals("I reed the reader's bread.", say("I read the reader's bread.", "read" to "reed"))
    }

    @Test
    fun smallLettersMatchAnyCase() {
        assertEquals("A jif, a jif and a jif.", say("A gif, a GIF and a Gif.", "gif" to "jif"))
    }

    @Test
    fun aCapitalMatchesExactly() {
        assertEquals("The United States and us.", say("The US and us.", "US" to "United States"))
    }

    @Test
    fun theLongerEntryWins() {
        assertEquals("NYT in NY.", say("New York Times in New York.", "New York" to "NY", "New York Times" to "NYT"))
    }

    @Test
    fun namesWithOtherLettersAndPunctuation() {
        assertEquals("Shiv-awn met Saint Mungo.", say("Siobhán met St. Mungo.", "Siobhán" to "Shiv-awn", "St." to "Saint"))
        assertEquals("Äiti ja ee-sa.", say("Äiti ja isä.", "isä" to "ee-sa"))
    }

    @Test
    fun aSymbolNeedsNoSpaceAroundIt() {
        assertEquals("5 degrees", say("5°", "°" to "degrees"))
        assertEquals("Tom and Jerry", say("Tom&Jerry", "&" to "and"))
    }

    @Test
    fun anEmptyListChangesNothing() {
        val text = "Nothing to do."
        assertSame(text, say(text))
        assertSame(text, say(text, "   " to "x"))
        assertSame(text, say(text, "absent" to "x"))
    }

    @Test
    fun aSentenceIsNeverEmptied() {
        assertEquals("Hm.", say("Hm.", "hm" to ""))
        assertEquals("Well, .", say("Well, hm.", "hm" to ""))
    }
}

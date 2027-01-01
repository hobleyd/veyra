package au.com.sharpblue.veyra.tv

import au.com.sharpblue.veyra.tv.slideshow.SongWords
import org.junit.Assert.assertEquals
import org.junit.Test

class SongWordsTest {
    @Test fun tidiesTitles() {
        assertEquals("Paint the Town", SongWords.title("Paint the Town (Mono Version) - 2002 Remaster"))
        assertEquals("Blue Road", SongWords.title("Blue Road [Live]"))
        assertEquals("Rock-a-bye", SongWords.title("Rock-a-bye"))
        assertEquals(null, SongWords.title("(Intro)"))
    }

    @Test fun picksThingsAPhotoCouldShowInTheOrderSung() {
        val lines = listOf("I love the sea at night", "Walking down the streets", "The sea, the sea, under skies of gold", "Nothing but a feeling")
        assertEquals(listOf("sea", "night", "street", "sky"), SongWords.picturable(lines))
        assertEquals(listOf("sea"), SongWords.picturable(lines, most = 1))
        assertEquals(emptyList<String>(), SongWords.picturable(listOf("Oh yeah, I know, I know")))
    }
}

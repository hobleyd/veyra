package au.com.sharpblue.veyra.tv

import au.com.sharpblue.veyra.tv.core.Song
import au.com.sharpblue.veyra.tv.playback.PlayQueue
import au.com.sharpblue.veyra.tv.playback.PlaySource
import au.com.sharpblue.veyra.tv.playback.RepeatMode
import kotlinx.serialization.json.Json
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class PlayQueueTest {
    private val json = Json { ignoreUnknownKeys = true }
    private fun song(id: String, playable: Boolean = true): Song =
        json.decodeFromString(if (playable) """{"id":"$id","title":"$id","streamUrl":"http://x/$id"}""" else """{"id":"$id","title":"$id"}""")
    private val abc = listOf("a", "b", "c").map(::song)
    private fun ids(q: PlayQueue?) = q!!.items.joinToString("") { it.id }

    @Test fun startsAtTheSongPicked() {
        assertEquals("b", PlayQueue().replaced(abc, 1)!!.current!!.id)
        val q = PlayQueue().replaced(abc, 2, shuffled = true)!!
        assertEquals("c", q.current!!.id)
        assertEquals(setOf("a", "b", "c"), q.items.map { it.id }.toSet())
    }

    @Test fun leavesOutWhatCannotPlay() {
        val q = PlayQueue().replaced(listOf(song("x", false)) + abc, 2)!!
        assertEquals("abc", ids(q))
        assertEquals("b", q.current!!.id)
        assertNull(PlayQueue().replaced(listOf(song("x", false))))
    }

    @Test fun repeatsOnlyWhenAsked() {
        val end = PlayQueue().replaced(abc, 2)!!
        assertNull(end.advanced())
        assertEquals(0, end.copy(repeat = RepeatMode.All).advanced()!!.index)
    }

    @Test fun unshufflingFindsTheSameCopy() {
        val twice = listOf(abc[0], abc[1], abc[0])
        val q = PlayQueue(items = listOf(abc[0], abc[1], abc[0]), original = twice, index = 2, shuffle = true)
        assertEquals(2, q.shuffled(false).index)
    }

    @Test fun addsAndRemoves() {
        var q = PlayQueue().replaced(abc, 1)!!.withNext(song("n")).withLast(listOf(song("z")))
        assertEquals("abncz", ids(q))
        q = q.without(0)
        assertEquals("bncz", ids(q))
        assertEquals("b", q.current!!.id)
        assertEquals("bncz", ids(q.without(0))) // the one playing stays
    }

    @Test fun survivesBeingSaved() {
        val q = PlayQueue().cycleStarted("library", abc, abc.reversed())!!
        val back = json.decodeFromString(PlayQueue.serializer(), json.encodeToString(PlayQueue.serializer(), q))
        assertEquals(q, back)
        assertEquals("library", back.cycleKey)
        assertTrue(back.source is PlaySource.Cycle)
    }
}

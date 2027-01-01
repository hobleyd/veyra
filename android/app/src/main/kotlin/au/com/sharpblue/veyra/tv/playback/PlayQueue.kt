package au.com.sharpblue.veyra.tv.playback

import au.com.sharpblue.veyra.tv.core.Song
import kotlinx.serialization.Serializable

@Serializable enum class RepeatMode { Off, All, One }

/** Where a queue came from, which decides the order it plays in. */
@Serializable
sealed interface PlaySource {
    /** An album: in its own order. */
    @Serializable data object Album : PlaySource
    /** A playlist, smart list, artist or the library: every song once, in
     *  random order, before any plays again. The engine remembers the cycle. */
    @Serializable data class Cycle(val key: String) : PlaySource
    /** Anything else: shuffled once. */
    @Serializable data object Once : PlaySource
}

/**
 * The play queue's rules, with nothing about sound: the same as
 * App/Playback/PlayQueue.swift, which explains them. A value: each change
 * gives a new queue. Songs are tracked by position, as a playlist can hold
 * the same one twice.
 */
@Serializable
data class PlayQueue(
    val items: List<Song> = emptyList(),
    /** In the order they were queued, for turning shuffle off again. */
    val original: List<Song> = emptyList(),
    val index: Int = 0,
    val shuffle: Boolean = false,
    val repeat: RepeatMode = RepeatMode.Off,
    val source: PlaySource = PlaySource.Album,
    /** For a cycle: the whole collection, to draw the next cycle from. */
    val pool: List<Song> = emptyList(),
) {
    val current get() = items.getOrNull(index)
    val isEmpty get() = items.isEmpty()
    val cycleKey get() = (source as? PlaySource.Cycle)?.key?.takeIf { shuffle }

    /** Null, if there's nothing to play. */
    fun replaced(songs: List<Song>, startAt: Int = 0, shuffled: Boolean = false): PlayQueue? {
        val playable = songs.withIndex().filter { it.value.playbackUri != null }
        if (playable.isEmpty()) return null
        val start = playable.indexOfLast { it.index <= startAt }.coerceAtLeast(0)
        val all = playable.map { it.value }
        val items = when {
            !shuffled -> all
            startAt > 0 -> listOf(all[start]) + all.filterIndexed { i, _ -> i != start }.shuffled()
            else -> all.shuffled()
        }
        return copy(items = items, original = all, index = if (shuffled) 0 else start, shuffle = shuffled,
                    source = if (shuffled) PlaySource.Once else PlaySource.Album, pool = emptyList())
    }

    fun cycleStarted(key: String, pool: List<Song>, order: List<Song>) =
        if (order.isEmpty()) null
        else copy(items = order, original = pool, index = 0, shuffle = true, source = PlaySource.Cycle(key), pool = pool)

    /** The next song, or null at the end. (A cycle's end is the player's.) */
    fun advanced() = when {
        index + 1 < items.size -> copy(index = index + 1)
        items.isNotEmpty() && repeat == RepeatMode.All && cycleKey == null -> copy(index = 0)
        else -> null
    }

    fun back() = if (index > 0) copy(index = index - 1) else null
    fun jumped(to: Int) = if (to in items.indices) copy(index = to) else null

    /** (Turning a cycle back on needs the engine: see VeyraPlayer.) */
    fun shuffled(on: Boolean): PlayQueue {
        val now = current
        if (on == shuffle || now == null) return copy(shuffle = on)
        if (source is PlaySource.Cycle && !on) {
            return copy(items = pool, original = pool, index = pool.indexOf(now).coerceAtLeast(0), shuffle = false)
        }
        if (on) return copy(items = listOf(now) + items.filterIndexed { i, _ -> i != index }.shuffled(), index = 0, shuffle = true)
        // The nth copy of it here is the nth copy there.
        val copy = items.take(index).count { it == now }
        val places = original.indices.filter { original[it] == now }
        return copy(items = original, index = places.getOrNull(copy) ?: places.firstOrNull() ?: 0, shuffle = false)
    }

    fun withNext(song: Song): PlayQueue {
        if (items.isEmpty()) return replaced(listOf(song)) ?: this
        val items = items.toMutableList().apply { add(index + 1, song) }
        return copy(items = items, original = if (shuffle) original + song else items)
    }

    fun withLast(songs: List<Song>): PlayQueue =
        if (items.isEmpty()) replaced(songs) ?: this else copy(items = items + songs, original = original + songs)

    /** Without the song at [i], which isn't the one playing. */
    fun without(i: Int): PlayQueue {
        if (i !in items.indices || i == index) return this
        val song = items[i]
        val items = items.filterIndexed { j, _ -> j != i }
        return copy(items = items, original = if (shuffle) original - song else items, index = if (i < index) index - 1 else index)
    }

    val isValid get() = if (items.isEmpty()) index == 0 else index in items.indices
}

package au.com.sharpblue.veyra.tv.playback

import android.content.Context
import androidx.annotation.OptIn
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.core.net.toUri
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.audio.AudioSink
import androidx.media3.exoplayer.audio.DefaultAudioSink
import androidx.media3.exoplayer.source.ProgressiveMediaSource
import androidx.media3.extractor.DefaultExtractorsFactory
import androidx.media3.extractor.mp3.Mp3Extractor
import au.com.sharpblue.veyra.tv.core.CycleOrder
import au.com.sharpblue.veyra.tv.core.MusicService
import au.com.sharpblue.veyra.tv.core.Settings
import au.com.sharpblue.veyra.tv.core.Song
import au.com.sharpblue.veyra.tv.core.SongAnalysis
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File

/**
 * Plays a queue of songs from their files, or streamed, at the same loudness:
 * App/Playback/Player.swift for the TV. Main thread only.
 */
@OptIn(UnstableApi::class)
class VeyraPlayer(
    private val context: Context,
    private val music: MusicService,
    private val settings: Settings,
    private val scope: CoroutineScope,
    dataDir: File,
    /** Keeps the music going when the app isn't on screen. */
    private val onPlaying: () -> Unit = {},
) {
    var queue by mutableStateOf(PlayQueue())
        private set
    var isPlaying by mutableStateOf(false)
        private set
    var elapsed by mutableDoubleStateOf(0.0)
        private set
    var duration by mutableDoubleStateOf(0.0)
        private set
    var error by mutableStateOf<String?>(null)
        private set
    /** Loudness and waveform: downloaded and measured songs only. */
    var analysis by mutableStateOf<SongAnalysis?>(null)
        private set
    var levelling by mutableStateOf(true)
        private set
    val current get() = queue.current
    /** Waiting for the engine to say what comes first. */
    var starting by mutableStateOf(false)
        private set

    val leveller = Leveller()
    val exo: ExoPlayer = ExoPlayer.Builder(context, object : DefaultRenderersFactory(context) {
        override fun buildAudioSink(context: Context, enableFloatOutput: Boolean, enableAudioTrackPlaybackParams: Boolean): AudioSink =
            DefaultAudioSink.Builder(context).setAudioProcessors(arrayOf(leveller)).build()
    })
        .setAudioAttributes(AudioAttributes.Builder().setUsage(C.USAGE_MEDIA).setContentType(C.AUDIO_CONTENT_TYPE_MUSIC).build(), true)
        .setHandleAudioBecomingNoisy(true)
        .setWakeMode(C.WAKE_MODE_NETWORK)
        .build()

    /** Exactly where the song is ([elapsed] only changes twice a second). */
    val time get() = if (loading != null) elapsed else exo.currentPosition / 1000.0

    private val saved = File(dataDir, "queue.json")
    private var savedQueue: PlayQueue? = null
    private var loading: Job? = null
    private var scrobbled = false
    private var pendingMark: Job? = null
    private var changedLevelling = false
    /** Bumped when the queue is changed, so an older rebuild of it that's
     *  waiting on the engine doesn't replace it. */
    private var generation = 0

    init {
        exo.addListener(object : Player.Listener {
            override fun onPlaybackStateChanged(state: Int) {
                if (state == Player.STATE_READY && exo.duration != C.TIME_UNSET) duration = exo.duration / 1000.0
                if (state == Player.STATE_ENDED && loading == null) finished()
            }

            // Also when another app takes the sound, or a remote's button.
            override fun onPlayWhenReadyChanged(playWhenReady: Boolean, reason: Int) {
                if (loading == null) isPlaying = playWhenReady
            }

            override fun onPlayerError(e: PlaybackException) {
                isPlaying = false
                error = "“${current?.title}” couldn't be played. " +
                    if (current?.isDownloaded == true) "The file may be damaged." else "Is the server reachable?"
            }
        })
        scope.launch {
            restore()
            runCatching { music.settings() }.onSuccess { if (!changedLevelling) applyLevelling(it.levelling) }
        }
        scope.launch {
            var n = 0
            while (true) {
                delay(500)
                if (!isPlaying || loading != null) continue
                elapsed = time
                scrobbleIfDue()
                if (++n % 10 == 0) settings.position = elapsed
            }
        }
    }

    // Starting things

    /** Plays [songs] from where they came from. [startAt]: the one picked. */
    fun play(songs: List<Song>, source: PlaySource, startAt: Int? = null) {
        val mine = ++generation
        starting = false
        if (songs.none { it.playbackUri != null }) {
            error = "Nothing here can be played. Is the server set up?"
            return
        }
        if (source !is PlaySource.Cycle) {
            queue = queue.replaced(songs, startAt ?: 0, shuffled = source == PlaySource.Once) ?: return
            load(play = true)
            return
        }
        val pool = songs.filter { it.playbackUri != null }
        val start = startAt?.let { songs.getOrNull(it)?.id }
        starting = true
        scope.launch {
            val order = runCatching { cycleOrder(source.key, pool, start) }.getOrNull()
            if (mine != generation) return@launch
            starting = false
            queue = order?.let { queue.cycleStarted(source.key, pool, pick(it.order, pool)) }
                // The engine couldn't help: a plain shuffle is next best.
                ?: queue.replaced(pool, pool.indexOfFirst { it.id == start }.coerceAtLeast(0), shuffled = true) ?: return@launch
            load(play = true)
        }
    }

    /** Asked for only once the last "played" mark has landed, so the song
     *  that just played can't come straight back. */
    private suspend fun cycleOrder(key: String, pool: List<Song>, start: String?): CycleOrder {
        pendingMark?.join()
        return music.cycleOrder(key, pool.map { it.id }, start)
    }

    private fun pick(ids: List<String>, pool: List<Song>): List<Song> {
        val byId = pool.associateBy { it.id }
        return ids.mapNotNull(byId::get)
    }

    private fun markPlayed() {
        val key = queue.cycleKey ?: return
        val id = current?.id ?: return
        val before = pendingMark
        pendingMark = scope.launch {
            before?.join()
            runCatching { music.cyclePlayed(key, id) }
        }
    }

    fun playNext(song: Song) = add { it.withNext(song) }
    fun playLast(songs: List<Song>) = add { it.withLast(songs) }
    private fun add(change: (PlayQueue) -> PlayQueue) {
        generation++
        val wasEmpty = queue.isEmpty
        queue = change(queue)
        if (wasEmpty) load(play = true) else save()
    }

    fun remove(i: Int) {
        generation++
        queue = queue.without(i)
        save()
    }

    // Controls

    fun toggle() = if (isPlaying) pause() else resume()

    fun pause() {
        isPlaying = false
        exo.pause()
        save()
    }

    fun resume() {
        if (current == null) return
        isPlaying = true
        when {
            loading != null -> {} // it starts when it's ready
            exo.mediaItemCount == 0 || exo.playerError != null -> load(play = true, at = elapsed)
            else -> { exo.play(); onPlaying() }
        }
    }

    fun next() {
        val mine = ++generation
        val key = queue.cycleKey
        val after = queue.advanced()
        if (after != null) {
            queue = after
            load(play = true)
        } else if (key != null) {
            // The cycle has played out: on to the next.
            val pool = queue.pool
            scope.launch {
                val order = runCatching { cycleOrder(key, pool, null) }.getOrNull()
                if (mine != generation) return@launch
                val started = order?.let { queue.cycleStarted(key, pool, pick(it.order, pool)) }
                if (started != null) { queue = started; load(play = true) } else stopAtEnd()
            }
        } else {
            stopAtEnd()
        }
    }

    private fun stopAtEnd() {
        if (queue.isEmpty) return
        pause()
        seek(0.0)
    }

    /** Back to the start of the song, or the one before if it only just started. */
    fun previous() {
        generation++
        val before = if (time > 3) null else queue.back()
        if (before == null) seek(0.0) else { queue = before; load(play = true) }
    }

    fun skipTo(i: Int) {
        generation++
        queue = queue.jumped(i) ?: return
        load(play = true)
    }

    fun seek(seconds: Double) {
        val to = seconds.coerceIn(0.0, duration.coerceAtLeast(0.0))
        elapsed = to
        leveller.startsAt = to
        if (loading == null) exo.seekTo((to * 1000).toLong())
        save()
    }

    fun setShuffle(on: Boolean) {
        val mine = ++generation
        val source = queue.source
        if (source is PlaySource.Cycle && on && !queue.shuffle) {
            val pool = queue.pool
            scope.launch {
                val order = runCatching { cycleOrder(source.key, pool, current?.id) }.getOrNull() ?: return@launch
                if (mine != generation) return@launch
                queue = queue.cycleStarted(source.key, pool, pick(order.order, pool)) ?: return@launch
                markPlayed()
                save()
            }
            return
        }
        queue = queue.shuffled(on)
        save()
    }

    fun cycleRepeat() {
        queue = queue.copy(repeat = RepeatMode.entries[(queue.repeat.ordinal + 1) % 3])
        save()
    }

    fun changeLevelling(on: Boolean) {
        changedLevelling = true
        applyLevelling(on)
        scope.launch { runCatching { music.setLevelling(on) } }
    }

    private fun applyLevelling(on: Boolean) {
        levelling = on
        leveller.enabled = on
    }

    // Loading

    private fun load(play: Boolean, at: Double = 0.0) {
        val song = current ?: return
        loading?.cancel()
        error = null
        scrobbled = false
        analysis = null
        elapsed = at
        duration = (song.duration ?: 0).toDouble()
        // Stop the last song now, rather than at the new one's gain. (Before
        // isPlaying is set, as the listener hears of it.)
        exo.pause()
        isPlaying = play
        if (play) markPlayed()
        save()
        loading = scope.launch {
            // The gain has to be known before the first sound.
            val measured = runCatching { music.songAnalysis(song.id) }.getOrNull()
            analysis = measured
            val uri = song.playbackUri
            if (uri == null) {
                loading = null
                isPlaying = false
                error = "“${song.title}” isn't on this TV, and there's no server to stream it from."
                return@launch
            }
            leveller.setGain(measured?.gainDb ?: 0.0)
            leveller.startsAt = at
            exo.setMediaSource(source(song, uri), (at * 1000).toLong())
            exo.prepare()
            loading = null
            // Decided now: the listener may have paused meanwhile.
            exo.playWhenReady = isPlaying
            if (isPlaying) onPlaying()
        }
    }

    private fun source(song: Song, uri: String): ProgressiveMediaSource {
        // Exact seeking in variable-bitrate MP3s means reading through them:
        // right for a file (lyrics depend on it), too slow for a stream.
        val extractors = DefaultExtractorsFactory().setConstantBitrateSeekingEnabled(true)
        if (song.isDownloaded) extractors.setMp3ExtractorFlags(Mp3Extractor.FLAG_ENABLE_INDEX_SEEKING)
        val item = MediaItem.Builder().setMediaId(song.id).setUri(uri.toUri()).setMediaMetadata(
            MediaMetadata.Builder().setTitle(song.title).setArtist(song.artist).setAlbumTitle(song.album)
                .setArtworkUri((song.coverPath?.let { "file://$it" } ?: song.coverUrl)?.toUri()).build()
        ).build()
        return ProgressiveMediaSource.Factory(DefaultDataSource.Factory(context), extractors).createMediaSource(item)
    }

    private fun finished() {
        scrobbleIfDue(force = true)
        if (queue.repeat == RepeatMode.One) load(play = true) else next()
    }

    /** Counts a play once half the song, or four minutes, has been heard. */
    private fun scrobbleIfDue(force: Boolean = false) {
        val song = current ?: return
        if (scrobbled || !(force || duration > 30 && (elapsed >= duration / 2 || elapsed >= 240))) return
        scrobbled = true
        val now = System.currentTimeMillis()
        scope.launch { runCatching { music.scrobble(song.id, now) } }
    }

    // Remembering the queue

    private fun save() {
        settings.position = elapsed
        val q = queue
        if (q === savedQueue) return
        savedQueue = q
        scope.launch(Dispatchers.IO) {
            runCatching {
                synchronized(saved) {
                    if (q !== savedQueue) return@synchronized // a newer one is on its way
                    val part = File(saved.path + ".part")
                    part.writeText(music.json.encodeToString(PlayQueue.serializer(), q))
                    part.renameTo(saved)
                }
            }
        }
    }

    /** Last time's queue, paused where it was. */
    private suspend fun restore() {
        val q = withContext(Dispatchers.IO) {
            runCatching { music.json.decodeFromString(PlayQueue.serializer(), saved.readText()) }.getOrNull()
        }
        if (q == null || !q.isValid || q.isEmpty || generation != 0) return
        queue = q
        savedQueue = q
        elapsed = settings.position
        duration = (current?.duration ?: 0).toDouble()
        analysis = current?.let { song -> runCatching { music.songAnalysis(song.id) }.getOrNull() }
    }
}

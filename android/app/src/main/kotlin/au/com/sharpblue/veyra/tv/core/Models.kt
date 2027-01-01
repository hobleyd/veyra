package au.com.sharpblue.veyra.tv.core

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonObject

// The engine's JSON as Kotlin types: the same as App/Core/Models.swift, which
// says more. Field names match core/src (camelCase).

@Serializable
data class Song(
    val id: String,
    val title: String,
    val album: String? = null,
    val albumId: String? = null,
    val artist: String? = null,
    val artistId: String? = null,
    val track: Int? = null,
    val discNumber: Int? = null,
    val year: Int? = null,
    val genre: String? = null,
    val duration: Int? = null,
    val bitRate: Int? = null,
    val suffix: String? = null,
    val size: Long? = null,
    val coverArt: String? = null,
    /** The downloaded file, if it has been synced. */
    val localPath: String? = null,
    val streamUrl: String? = null,
    val coverUrl: String? = null,
    val coverPath: String? = null,
) {
    val isDownloaded get() = localPath != null
    /** The file if there is one, else the server. */
    val playbackUri get() = localPath?.let { "file://$it" } ?: streamUrl
    val subtitle get() = listOfNotNull(artist, album).joinToString(" · ")
}

/** Anything shown as a cover with a name. */
interface Covered {
    val coverUrl: String?
    val coverPath: String?
}

@Serializable
data class Album(
    val id: String, val name: String, val artist: String? = null, val artistId: String? = null,
    val coverArt: String? = null, val songCount: Int? = null, val duration: Int? = null, val year: Int? = null,
    val genre: String? = null, override val coverUrl: String? = null, override val coverPath: String? = null,
    /** The sync item id, when this album is set to sync. */
    val synced: Int? = null,
) : Covered

@Serializable
data class Artist(
    val id: String, val name: String, val coverArt: String? = null, val albumCount: Int? = null,
    val songCount: Int? = null, override val coverUrl: String? = null, override val coverPath: String? = null,
    val synced: Int? = null,
) : Covered

@Serializable
data class Playlist(
    val id: String, val name: String, val owner: String? = null, val songCount: Int? = null,
    val duration: Int? = null, val coverArt: String? = null, override val coverUrl: String? = null,
    override val coverPath: String? = null, val synced: Int? = null,
) : Covered

@Serializable
data class Genre(val value: String, val songCount: Int? = null, val albumCount: Int? = null)

@Serializable
enum class AlbumListType(val title: String) {
    @SerialName("newest") Newest("Recently Added"),
    @SerialName("recent") Recent("Recently Played"),
    @SerialName("frequent") Frequent("Most Played"),
    @SerialName("random") Random("Random"),
    @SerialName("starred") Starred("Starred"),
    @SerialName("highest") Highest("Top Rated"),
    @SerialName("alphabeticalByName") ByName("By Name"),
    @SerialName("alphabeticalByArtist") ByArtist("By Artist"),
}

@Serializable
data class SmartRule(
    val genres: List<String>? = null, val fromYear: Int? = null, val toYear: Int? = null,
    val list: AlbumListType? = null, val limit: Int = 500,
)

@Serializable
data class SmartList(
    val id: Int, val name: String, val rule: SmartRule, val preset: Boolean = false,
    val description: String = "", val synced: Int? = null,
)

@Serializable
data class SmartPreview(val count: Int, val bytes: Long, val songs: List<Song>)

/** Something set to sync. */
@Serializable
data class SyncItem(
    val id: Int, val kind: String, val ref: String, val name: String, val subtitle: String? = null,
    val coverArt: String? = null, val syncedAt: Long? = null, val error: String? = null,
    val songCount: Int = 0, val downloaded: Int = 0, val bytes: Long = 0,
    override val coverUrl: String? = null, override val coverPath: String? = null,
) : Covered {
    val kindTitle get() = when (kind) {
        "album" -> "Album"
        "artist" -> "Artist"
        "playlist" -> "Playlist"
        "smart" -> "Smart list"
        else -> kind.replaceFirstChar(Char::uppercase)
    }

    /** "Album · 12 of 20 · 310 MB", or the problem if the last sync had one. */
    val detail: String get() {
        if (error != null) return "$kindTitle · $error"
        if (songCount == 0) return "$kindTitle · waiting for the next sync"
        return listOfNotNull(
            kindTitle,
            if (downloaded == songCount) "$songCount songs" else "$downloaded of $songCount",
            if (bytes > 0) Format.bytes(bytes) else null,
        ).joinToString(" · ")
    }
}

@Serializable
data class SyncStatus(
    val running: Boolean = false, val phase: String = "idle", val current: String? = null,
    val done: Int = 0, val total: Int = 0, val bytesDone: Long = 0, val bytesTotal: Long = 0,
    val failed: Int = 0, val errors: List<String> = emptyList(), val finishedAt: Long? = null,
    val result: String? = null,
) {
    val fraction: Float get() = when {
        phase == "downloading" && bytesTotal > 0 -> (bytesDone.toFloat() / bytesTotal).coerceAtMost(1f)
        total > 0 -> done.toFloat() / total
        else -> 0f
    }
    val phaseTitle: String get() {
        val at = "${minOf(done + 1, total)} of $total"
        return when (phase) {
            "checking" -> "Checking the server"
            "downloading" -> "Downloading $at"
            "rechecking" -> "Checking damaged songs $at"
            "covers" -> "Fetching cover art"
            "analyzing" -> "Measuring loudness $at"
            "cleaning" -> "Tidying up"
            else -> "Idle"
        }
    }
}

@Serializable data class Storage(val songs: Int, val bytes: Long, val pending: Int)
@Serializable data class EngineSettings(val maxBitrate: Int = 0, val levelling: Boolean = true, val configured: Boolean = false)
/** The rest of a collection's shuffle cycle (song ids, in playing order). */
@Serializable data class CycleOrder(val order: List<String>, val newCycle: Boolean = false)
/** A downloaded song whose file is damaged, and how much of it plays (0..1). */
@Serializable
data class DamagedSong(val song: Song, val decoded: Double) {
    val damage get() = if (decoded <= 0) "Won't play at all" else "Only the first ${(decoded * 100).toInt()}% plays"
}
/** A downloaded song's measured loudness, and the level (0-255) of equal slices of it. */
@Serializable data class SongAnalysis(val gainDb: Double, val loudness: Double = 0.0, val peak: Double = 0.0, val waveform: List<Int> = emptyList())
/** Bass, middle and treble `hz` times a second. */
@Serializable data class SongBands(val hz: Int, val bands: List<Int>)
@Serializable data class LyricLine(val time: Double, val text: String)
@Serializable data class SongLyrics(val source: String, val lines: List<LyricLine>)
@Serializable data class ArtistDetail(val artist: Artist, val albums: List<Album>)
@Serializable data class AlbumDetail(val album: Album, val songs: List<Song>)
@Serializable data class PlaylistDetail(val playlist: Playlist, val songs: List<Song>)
@Serializable data class SearchResults(val artists: List<Artist>, val albums: List<Album>, val songs: List<Song>) {
    val isEmpty get() = artists.isEmpty() && albums.isEmpty() && songs.isEmpty()
}
@Serializable data class Ping(val version: String)

object Format {
    fun duration(seconds: Int?): String {
        val s = seconds ?: 0
        if (s <= 0) return ""
        val h = s / 3600
        return if (h > 0) "%d:%02d:%02d".format(h, s % 3600 / 60, s % 60) else "%d:%02d".format(s / 60, s % 60)
    }

    fun time(seconds: Double) = duration(if (seconds.isFinite()) seconds.toInt() else 0).ifEmpty { "0:00" }

    fun bytes(n: Long) = when {
        n >= 1_000_000_000 -> "%.1f GB".format(n / 1e9)
        n >= 1_000_000 -> "%.0f MB".format(n / 1e6)
        else -> "%.0f KB".format(n / 1e3)
    }

    fun songs(n: Int) = if (n == 1) "1 song" else "$n songs"
    fun ago(epochSeconds: Long, now: Long = System.currentTimeMillis() / 1000): String {
        val s = now - epochSeconds
        return when {
            s < 60 -> "just now"
            s < 3600 -> "${s / 60} min ago"
            s < 86_400 -> "${s / 3600} h ago"
            else -> "${s / 86_400} days ago"
        }
    }
}

/** The keys shuffle cycles are remembered under (core/src/db/cycles.rs). */
object Collection {
    const val LIBRARY = "library:all"
    fun of(item: SyncItem) = "${item.kind}:${item.ref}"
    fun playlist(id: String) = "playlist:$id"
    fun smart(id: Int) = "smart:$id"
    fun artist(id: String) = "artist:$id"
}

/** A Quick Connect code to show, and what the engine needs to see if it's been approved. */
@Serializable data class JellyfinCode(val code: String, val waiting: JsonObject)
@Serializable data class JellyfinAlbum(val id: String, val name: String)

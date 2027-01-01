package au.com.sharpblue.veyra.tv.core

import android.util.Base64
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.decodeFromJsonElement
import kotlinx.serialization.json.encodeToJsonElement
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import java.io.File

/** The Rust engine (android/engine), which the iPhone app shares. */
internal object NativeEngine {
    init { System.loadLibrary("veyra_android") }
    @JvmStatic external fun open(dir: String): Long
    @JvmStatic external fun call(core: Long, method: String, args: String): String
}

/** [code] is Subsonic's, or 401 when a Jellyfin login no longer works. */
class EngineException(message: String, val code: Int? = null) : Exception(message)

/**
 * Everything the app asks of the engine, typed (as MusicService.swift is).
 * The calls block, so they run off the main thread.
 */
class MusicService(dataDir: File, private val io: CoroutineDispatcher = Dispatchers.IO) {
    private val core = NativeEngine.open(dataDir.apply { mkdirs() }.path)
    val json = Json { ignoreUnknownKeys = true; explicitNulls = false; coerceInputValues = true }

    fun callNow(method: String, vararg args: Pair<String, Any?>): JsonElement {
        val body = JsonObject(args.filter { it.second != null }.associate { (k, v) -> k to element(v) })
        val answer = json.parseToJsonElement(NativeEngine.call(core, method, body.toString())).jsonObject
        answer["error"]?.jsonObject?.let { throw EngineException(it["message"]?.jsonPrimitive?.content ?: "The engine failed.", it["code"]?.jsonPrimitive?.intOrNull) }
        return answer["ok"] ?: JsonNull
    }

    private fun element(v: Any?): JsonElement = when (v) {
        null -> JsonNull
        is JsonElement -> v
        is Number -> JsonPrimitive(v)
        is Boolean -> JsonPrimitive(v)
        is List<*> -> JsonArray(v.map(::element))
        else -> JsonPrimitive(v.toString())
    }

    private suspend inline fun <reified T> call(method: String, vararg args: Pair<String, Any?>): T =
        withContext(io) { json.decodeFromJsonElement<T>(callNow(method, *args)) }

    private suspend fun run(method: String, vararg args: Pair<String, Any?>) {
        withContext(io) { callNow(method, *args) }
    }

    // Server and account
    suspend fun settings(): EngineSettings = call("settings")
    suspend fun ping(): Ping = call("ping")
    suspend fun setMaxBitrate(kbps: Int) = run("set_max_bitrate", "maxBitrate" to kbps)
    suspend fun setLevelling(on: Boolean) = run("set_levelling", "on" to on)

    // Browsing the server
    suspend fun artists(): List<Artist> = call("artists")
    suspend fun artist(id: String): ArtistDetail = call("artist", "id" to id)
    suspend fun album(id: String): AlbumDetail = call("album", "id" to id)
    suspend fun albumList(type: AlbumListType, genre: String?, offset: Int, size: Int): List<Album> = call(
        "album_list", "type" to if (genre != null) "byGenre" else json.encodeToJsonElement(type),
        "genre" to genre, "offset" to offset, "size" to size,
    )
    suspend fun playlists(): List<Playlist> = call("playlists")
    suspend fun playlist(id: String): PlaylistDetail = call("playlist", "id" to id)
    suspend fun genres(): List<Genre> = call("genres")
    suspend fun search(query: String): SearchResults = call("search", "query" to query)

    // Smart lists
    suspend fun smartLists(): List<SmartList> = call("smart_lists")
    suspend fun smartPreview(rule: SmartRule): SmartPreview = call("smart_preview", "rule" to json.encodeToJsonElement(rule))
    suspend fun saveSmartList(id: Int?, name: String, rule: SmartRule): Int =
        call("smart_save", "id" to id, "name" to name, "rule" to json.encodeToJsonElement(rule))
    suspend fun deleteSmartList(id: Int) = run("smart_delete", "id" to id)

    // What syncs
    suspend fun syncItems(kind: String? = null): List<SyncItem> = call("sync_items", "kind" to kind)
    suspend fun addSyncItem(kind: String, ref: String, name: String, subtitle: String?, coverArt: String?): Int =
        call("sync_add", "kind" to kind, "ref" to ref, "name" to name, "subtitle" to subtitle, "coverArt" to coverArt)
    suspend fun removeSyncItem(id: Int) = run("sync_remove", "id" to id)
    suspend fun startSync() = run("sync_start")
    suspend fun cancelSync() = run("sync_cancel")
    suspend fun syncStatus(): SyncStatus = call("sync_status")

    // What's on the TV
    suspend fun libraryItems(kind: String): List<SyncItem> = call("lib_items", "kind" to kind)
    suspend fun libraryItemSongs(id: Int): List<Song> = call("lib_item_songs", "id" to id)
    suspend fun libraryAlbums(artistId: String? = null): List<Album> = call("lib_albums", "artistId" to artistId)
    suspend fun libraryAlbumSongs(id: String): List<Song> = call("lib_album_songs", "id" to id)
    suspend fun libraryArtists(): List<Artist> = call("lib_artists")
    suspend fun libraryArtistSongs(id: String): List<Song> = call("lib_artist_songs", "id" to id)
    suspend fun librarySongs(): List<Song> = call("lib_songs")
    suspend fun storage(): Storage = call("storage")
    suspend fun removeAllDownloads() = run("remove_all_downloads")
    suspend fun damagedSongs(): List<DamagedSong> = call("damaged_songs")

    // Playback
    suspend fun scrobble(songId: String, timeMs: Long) = run("scrobble", "id" to songId, "time" to timeMs)
    suspend fun cycleOrder(collection: String, songIds: List<String>, start: String?): CycleOrder =
        call("cycle_order", "collection" to collection, "songIds" to songIds, "start" to start)
    suspend fun cyclePlayed(collection: String, songId: String) = run("cycle_played", "collection" to collection, "id" to songId)
    suspend fun songAnalysis(id: String): SongAnalysis? = call("song_analysis", "id" to id)
    /** Null if it isn't downloaded. Decodes the file, so it takes a moment. */
    suspend fun songBands(id: String): SongBands? = call("song_bands", "id" to id)
    /** Saved ones, or looked up (which fails when offline). */
    suspend fun lyrics(song: Song): SongLyrics = call(
        "lyrics", "id" to song.id, "title" to song.title, "artist" to song.artist, "album" to song.album, "duration" to song.duration,
    )

    // Photos from Jellyfin. `login` is the engine's own, kept in Settings.
    suspend fun jellyfinStart(url: String, device: String): JellyfinCode = call("jellyfin_start", "url" to url, "device" to device)
    /** The login once the code is approved, or null. Never an administrator's. */
    suspend fun jellyfinCheck(code: JellyfinCode): JsonObject? = call<JsonElement>("jellyfin_check", "waiting" to code.waiting, "allowAdmin" to false) as? JsonObject
    suspend fun jellyfinAlbums(login: JsonObject): List<PhotoAlbum> = call("jellyfin_albums", "login" to login)
    suspend fun jellyfinRandom(login: JsonObject, album: String?, count: Int = 50, year: Int? = null): List<String> =
        call("jellyfin_random", "login" to login, "album" to album, "count" to count, "year" to year)
    suspend fun jellyfinPhoto(login: JsonObject, id: String): ByteArray =
        Base64.decode(call<String>("jellyfin_photo", "login" to login, "id" to id), Base64.DEFAULT)
    suspend fun jellyfinSignOut(login: JsonObject) = run("jellyfin_sign_out", "login" to login)

    // Photos from Immich. The engine checks the address is https and keeps the key to it.
    private fun immich(url: String, key: String) = JsonObject(mapOf("url" to JsonPrimitive(url), "key" to JsonPrimitive(key)))
    suspend fun immichAlbums(url: String, key: String): List<PhotoAlbum> = call("immich_albums", "immich" to immich(url, key))
    suspend fun immichRandom(url: String, key: String, album: String?, count: Int = 50, year: Int? = null): List<String> =
        call("immich_random", "immich" to immich(url, key), "album" to album, "count" to count, "year" to year)
    /** Photos like the song's title and the things its lyrics mention, leaving out [shown]. */
    suspend fun immichMatches(url: String, key: String, title: String, lyrics: List<String>, album: String?, shown: List<String>): List<String> =
        call("immich_matches", "immich" to immich(url, key), "title" to title, "lyrics" to lyrics, "album" to album, "shown" to shown)
    suspend fun immichPhoto(url: String, key: String, id: String): ByteArray =
        Base64.decode(call<String>("immich_photo", "immich" to immich(url, key), "id" to id), Base64.DEFAULT)
}

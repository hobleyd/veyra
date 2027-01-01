package au.com.sharpblue.veyra.tv.slideshow

import android.Manifest
import android.content.ContentUris
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.os.Build
import android.provider.MediaStore
import android.util.Size
import au.com.sharpblue.veyra.tv.core.EngineException
import au.com.sharpblue.veyra.tv.core.MusicService
import au.com.sharpblue.veyra.tv.core.PhotoMatch
import au.com.sharpblue.veyra.tv.core.PhotoPlace
import au.com.sharpblue.veyra.tv.core.Settings
import au.com.sharpblue.veyra.tv.core.Song
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonPrimitive
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.util.concurrent.TimeUnit

@Serializable data class ImmichAlbum(val id: String, val albumName: String, val assetCount: Int = 0)
@Serializable private data class ImmichAsset(val id: String)
@Serializable private data class ImmichFound(val assets: ImmichAssets)
@Serializable private data class ImmichAssets(val items: List<ImmichAsset>)

/**
 * Random photos from an Immich server (immich.app), by its public API. The
 * key only goes over https, and only to the address given: a redirect, which
 * could take it somewhere else, isn't followed. (Plain http works to this
 * device itself, for the tests.)
 */
class Immich(private val url: String, private val key: String) {
    private val json = Json { ignoreUnknownKeys = true }

    private fun ask(path: String, body: String? = null): ByteArray {
        val address = url.toHttpUrlOrNull() ?: throw IOException("That isn't a server's address. It should look like https://immich.example.com.")
        if (!address.isHttps && address.host !in listOf("127.0.0.1", "localhost", "::1"))
            throw IOException("Veyra only connects to Immich over https. With http, anyone on the network could copy the key and see your photos.")
        val request = Request.Builder().url("$url/api/$path").header("x-api-key", key).header("Accept", "*/*")
        if (body != null) request.post(body.toRequestBody("application/json".toMediaType()))
        keyed.newCall(request.build()).execute().use { r ->
            if (r.code == 401 || r.code == 403) throw IOException("Immich refused the key. It needs asset.read, asset.view and album.read.")
            if (r.isRedirect) throw IOException("The server sent Veyra to another address. Enter the address Immich itself is at.")
            if (!r.isSuccessful) throw IOException("Immich answered HTTP ${r.code}.")
            return r.body?.bytes() ?: ByteArray(0)
        }
    }

    suspend fun albums(): List<ImmichAlbum> = withContext(Dispatchers.IO) {
        json.decodeFromString<List<ImmichAlbum>>(String(ask("albums"))).sortedBy { it.albumName.lowercase() }
    }

    private fun filters(album: String?, year: Int? = null) = buildString {
        append(""""type":"IMAGE"""")
        if (album != null) append(""","albumIds":[${JsonPrimitive(album)}]""")
        if (year != null) append(""","takenAfter":"$year-01-01T00:00:00.000Z","takenBefore":"${year + 1}-01-01T00:00:00.000Z"""")
    }

    /** Photos at random, all taken in [year] if it's given. */
    suspend fun random(count: Int, album: String?, year: Int? = null): List<String> = withContext(Dispatchers.IO) {
        json.decodeFromString<List<ImmichAsset>>(String(ask("search/random", """{${filters(album, year)},"size":$count}"""))).map { it.id }
    }

    /** The photos that look most like [query] describes, best first, by Immich's smart search. */
    suspend fun search(query: String, count: Int, album: String?): List<String> = withContext(Dispatchers.IO) {
        val body = """{${filters(album)},"query":${JsonPrimitive(query)},"size":$count}"""
        json.decodeFromString<ImmichFound>(String(ask("search/smart", body))).assets.items.map { it.id }
    }

    /** About 1440 pixels, and the right way up. */
    suspend fun picture(id: String): ByteArray = withContext(Dispatchers.IO) { ask("assets/$id/thumbnail?size=preview") }

    companion object {
        /** For album covers, which carry no key. */
        val client: OkHttpClient = OkHttpClient.Builder().callTimeout(30, TimeUnit.SECONDS).build()
        private val keyed = client.newBuilder().followRedirects(false).followSslRedirects(false).build()
    }
}

/** Pictures for the slideshow, from wherever the settings say. */
class PhotoSource(
    private val context: Context,
    private val settings: Settings,
    private val music: MusicService,
    private val playing: () -> Song?,
    private val songs: () -> List<Song>,
    private val lyricsOf: suspend (Song) -> List<String> = { song -> music.lyrics(song).lines.map { it.text } },
) {
    private var deck = ArrayDeque<String>()
    private var deckIs: Any? = null
    private var lastCover: String? = null
    // Shown lately, so that a song's best matches don't come round again and again.
    private val shown = LinkedHashSet<String>()

    /** What the photos are to go with: the song's year, or its words; null for any photos. */
    private val matching: Song?
        get() = playing().takeIf {
            when (settings.photoMatch) {
                PhotoMatch.Off -> false
                PhotoMatch.Year -> it?.year != null
                PhotoMatch.Words -> settings.photoPlace == PhotoPlace.Immich
            }
        }

    /** The next picture as a file's bytes, or an album cover if there are none. */
    suspend fun next(): ByteArray? {
        val place = settings.photoPlace
        val from = listOf(place, settings.immichUrl, settings.immichKey, settings.immichAlbum, settings.jellyfin, settings.jellyfinAlbum,
                          settings.photoMatch, matching?.id)
        if (from != deckIs) { deck.clear(); deckIs = from }
        repeat(5) {
            val picture = runCatching {
                when (place) {
                    PhotoPlace.Immich -> immich()
                    PhotoPlace.Jellyfin -> jellyfin()
                    PhotoPlace.Device -> device()
                    PhotoPlace.Covers -> return cover()
                }
            }.getOrNull()
            if (picture != null) return picture
        }
        return cover()
    }

    /** The next id from the deck, filling it with [deal] when it's empty. */
    private suspend fun dealt(deal: suspend () -> List<String>): String? {
        if (deck.isEmpty()) deck.addAll(deal())
        val id = deck.removeFirstOrNull() ?: return null
        shown.remove(id)
        shown.add(id)
        while (shown.size > SHOWN_KEPT) shown.remove(shown.first())
        return id
    }

    private suspend fun immich(): ByteArray? {
        if (settings.immichUrl.isEmpty()) return null
        val immich = Immich(settings.immichUrl, settings.immichKey)
        val album = settings.immichAlbum
        val song = matching
        val id = dealt {
            when {
                song == null -> immich.random(50, album)
                settings.photoMatch == PhotoMatch.Year -> immich.random(50, album, song.year).ifEmpty { immich.random(50, album) }
                else -> mixed(matches(immich, song, album), immich.random(50, album))
            }
        }
        return id?.let { immich.picture(it) }
    }

    /**
     * The photos most like the song's title, then those most like each thing
     * its lyrics mention, leaving out any shown lately. Only the first few of
     * each: the search always answers, however poor its best guesses.
     */
    private suspend fun matches(immich: Immich, song: Song, album: String?): List<String> {
        val lyrics = runCatching { lyricsOf(song) }.getOrDefault(emptyList())
        val searches = listOfNotNull(SongWords.title(song.title)?.let { it to TITLE_MATCHES }) +
            SongWords.picturable(lyrics).map { it to WORD_MATCHES }
        val found = LinkedHashSet<String>()
        for ((query, count) in searches) {
            runCatching { immich.search(query, count * 2, album) }.getOrNull()
                ?.filter { it !in shown && it !in found }?.take(count)?.let(found::addAll)
        }
        return found.toList()
    }

    /** Matches taking turns with others, so a poor match isn't all there is. */
    private fun mixed(matches: List<String>, others: List<String>): List<String> {
        val rest = others.filter { it !in matches }.iterator()
        return buildList {
            for (id in matches) { add(id); if (rest.hasNext()) add(rest.next()) }
            rest.forEach(::add)
        }
    }

    private suspend fun jellyfin(): ByteArray? {
        val login = settings.jellyfin ?: return null
        val year = matching?.year?.takeIf { settings.photoMatch == PhotoMatch.Year }
        try {
            val id = dealt {
                year?.let { music.jellyfinRandom(login, settings.jellyfinAlbum, year = it) }.orEmpty()
                    .ifEmpty { music.jellyfinRandom(login, settings.jellyfinAlbum) }
            }
            return id?.let { music.jellyfinPhoto(login, it) }
        } catch (e: EngineException) {
            // Taken back on the server, so there's no sense in keeping it.
            if (e.code == 401 && settings.jellyfin == login) settings.saveJellyfin(null)
            throw e
        }
    }

    private suspend fun device(): ByteArray? = withContext(Dispatchers.IO) {
        if (!allowed(context)) return@withContext null
        val all = MediaStore.Images.Media.EXTERNAL_CONTENT_URI
        val year = matching?.year?.takeIf { settings.photoMatch == PhotoMatch.Year }
        fun ids(taken: Int?): List<String> {
            val (where, args) = if (taken == null) null to null else {
                val start = java.util.GregorianCalendar(java.util.TimeZone.getTimeZone("UTC")).apply { clear(); set(taken, 0, 1) }.timeInMillis
                val end = java.util.GregorianCalendar(java.util.TimeZone.getTimeZone("UTC")).apply { clear(); set(taken + 1, 0, 1) }.timeInMillis
                "${MediaStore.Images.Media.DATE_TAKEN} >= ? AND ${MediaStore.Images.Media.DATE_TAKEN} < ?" to arrayOf("$start", "$end")
            }
            val found = ArrayList<String>()
            context.contentResolver.query(all, arrayOf(MediaStore.Images.Media._ID), where, args, null)?.use { c ->
                while (c.moveToNext()) found += c.getLong(0).toString()
            }
            return found.shuffled()
        }
        val id = dealt { year?.let(::ids).orEmpty().ifEmpty { ids(null) } } ?: return@withContext null
        val uri = ContentUris.withAppendedId(all, id.toLong())
        val picture = if (Build.VERSION.SDK_INT >= 29) {
            context.contentResolver.loadThumbnail(uri, Size(1280, 1280), null)
        } else {
            val size = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            context.contentResolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, size) }
            val options = BitmapFactory.Options().apply { inSampleSize = maxOf(1, maxOf(size.outWidth, size.outHeight) / 1280) }
            context.contentResolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, options) }
        } ?: return@withContext null
        ByteArrayOutputStream().also { picture.compress(Bitmap.CompressFormat.JPEG, 85, it) }.toByteArray()
    }

    /** One from the queue, the playing song's first. */
    private suspend fun cover(): ByteArray? = withContext(Dispatchers.IO) {
        val songs = songs()
        if (songs.isEmpty()) return@withContext null
        val first = songs.first()
        val song = if (first.id != lastCover) first else songs.random()
        lastCover = first.id
        runCatching {
            song.coverPath?.let { File(it).takeIf(File::exists)?.readBytes() }
                ?: song.coverUrl?.let { url -> Immich.client.newCall(Request.Builder().url(url).build()).execute().use { if (it.isSuccessful) it.body?.bytes() else null } }
        }.getOrNull()
    }

    companion object {
        private const val SHOWN_KEPT = 300
        private const val TITLE_MATCHES = 5
        private const val WORD_MATCHES = 3
        val permission = if (Build.VERSION.SDK_INT >= 33) Manifest.permission.READ_MEDIA_IMAGES else Manifest.permission.READ_EXTERNAL_STORAGE
        fun allowed(context: Context) = context.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED
    }
}

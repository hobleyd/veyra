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
import okhttp3.OkHttpClient
import okhttp3.Request
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.concurrent.TimeUnit

/** For album covers, which carry no key. */
private val coverClient: OkHttpClient = OkHttpClient.Builder().callTimeout(30, TimeUnit.SECONDS).build()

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
        val (url, key) = settings.immichUrl to settings.immichKey
        if (url.isEmpty()) return null
        val album = settings.immichAlbum
        val song = matching
        val id = dealt {
            when {
                song == null -> music.immichRandom(url, key, album)
                settings.photoMatch == PhotoMatch.Year ->
                    music.immichRandom(url, key, album, year = song.year).ifEmpty { music.immichRandom(url, key, album) }
                else -> {
                    val lyrics = runCatching { lyricsOf(song) }.getOrDefault(emptyList())
                    val matches = runCatching { music.immichMatches(url, key, song.title, lyrics, album, shown.toList()) }.getOrDefault(emptyList())
                    mixed(matches, music.immichRandom(url, key, album))
                }
            }
        }
        return id?.let { music.immichPhoto(url, key, it) }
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
                ?: song.coverUrl?.let { url -> coverClient.newCall(Request.Builder().url(url).build()).execute().use { if (it.isSuccessful) it.body?.bytes() else null } }
        }.getOrNull()
    }

    companion object {
        private const val SHOWN_KEPT = 300
        val permission = if (Build.VERSION.SDK_INT >= 33) Manifest.permission.READ_MEDIA_IMAGES else Manifest.permission.READ_EXTERNAL_STORAGE
        fun allowed(context: Context) = context.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED
    }
}

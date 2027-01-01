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
import au.com.sharpblue.veyra.tv.core.PhotoPlace
import au.com.sharpblue.veyra.tv.core.Settings
import au.com.sharpblue.veyra.tv.core.Song
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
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

    suspend fun random(count: Int, album: String?): List<String> = withContext(Dispatchers.IO) {
        val albums = if (album == null) "" else ""","albumIds":["$album"]"""
        json.decodeFromString<List<ImmichAsset>>(String(ask("search/random", """{"type":"IMAGE","size":$count$albums}"""))).map { it.id }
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
class PhotoSource(private val context: Context, private val settings: Settings, private val music: MusicService, private val songs: () -> List<Song>) {
    private var deck = ArrayDeque<String>()
    private var deckIs: Any? = null
    private var lastCover: String? = null

    /** The next picture as a file's bytes, or an album cover if there are none. */
    suspend fun next(): ByteArray? {
        val place = settings.photoPlace
        val from = listOf(place, settings.immichUrl, settings.immichKey, settings.immichAlbum, settings.jellyfin, settings.jellyfinAlbum)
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

    private suspend fun immich(): ByteArray? {
        if (settings.immichUrl.isEmpty()) return null
        val immich = Immich(settings.immichUrl, settings.immichKey)
        if (deck.isEmpty()) deck.addAll(immich.random(50, settings.immichAlbum))
        return deck.removeFirstOrNull()?.let { immich.picture(it) }
    }

    private suspend fun jellyfin(): ByteArray? {
        val login = settings.jellyfin ?: return null
        try {
            if (deck.isEmpty()) deck.addAll(music.jellyfinRandom(login, settings.jellyfinAlbum))
            return deck.removeFirstOrNull()?.let { music.jellyfinPhoto(login, it) }
        } catch (e: EngineException) {
            // Taken back on the server, so there's no sense in keeping it.
            if (e.code == 401 && settings.jellyfin == login) settings.saveJellyfin(null)
            throw e
        }
    }

    private suspend fun device(): ByteArray? = withContext(Dispatchers.IO) {
        if (!allowed(context)) return@withContext null
        val all = MediaStore.Images.Media.EXTERNAL_CONTENT_URI
        if (deck.isEmpty()) {
            context.contentResolver.query(all, arrayOf(MediaStore.Images.Media._ID), null, null, null)?.use { c ->
                val ids = ArrayList<String>()
                while (c.moveToNext()) ids += c.getLong(0).toString()
                deck.addAll(ids.shuffled())
            }
        }
        val uri = ContentUris.withAppendedId(all, (deck.removeFirstOrNull() ?: return@withContext null).toLong())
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
        val permission = if (Build.VERSION.SDK_INT >= 33) Manifest.permission.READ_MEDIA_IMAGES else Manifest.permission.READ_EXTERNAL_STORAGE
        fun allowed(context: Context) = context.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED
    }
}

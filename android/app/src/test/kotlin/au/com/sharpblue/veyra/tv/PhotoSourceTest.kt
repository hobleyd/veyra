package au.com.sharpblue.veyra.tv

import androidx.test.core.app.ApplicationProvider
import au.com.sharpblue.veyra.tv.core.EngineException
import au.com.sharpblue.veyra.tv.core.MusicService
import au.com.sharpblue.veyra.tv.core.PhotoMatch
import au.com.sharpblue.veyra.tv.core.PhotoPlace
import au.com.sharpblue.veyra.tv.core.Settings
import au.com.sharpblue.veyra.tv.core.Song
import au.com.sharpblue.veyra.tv.core.Vault
import au.com.sharpblue.veyra.tv.slideshow.PhotoSource
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config

@RunWith(RobolectricTestRunner::class)
@Config(application = TestApp::class)
class PhotoSourceTest {
    private val server = MockWebServer()
    private val asked = java.util.Collections.synchronizedList(mutableListOf<String>())
    private val settings = Settings(ApplicationProvider.getApplicationContext(), object : Vault {
        override fun seal(text: String) = text
        override fun open(sealed: String) = sealed
    })
    private val music by lazy { MusicService(java.nio.file.Files.createTempDirectory("veyra").toFile()) }
    private val url get() = server.url("/").toString().trimEnd('/')

    // Immich's ids are UUIDs, so the photos here have names that stand for one.
    private val names = java.util.concurrent.ConcurrentHashMap<String, String>()
    private fun id(name: String) = "%08x-0000-0000-0000-%012x".format(name.hashCode(), name.hashCode().toLong() and 0xffffffffL).also { names[it] = name }
    private fun ids(vararg names: String) = names.joinToString(",") { """{"id":"${id(it)}"}""" }
    private val jpeg = byteArrayOf(0xFF.toByte(), 0xD8.toByte(), 0xFF.toByte())
    /** A photo's name, or "cover". */
    private fun ByteArray.name() = if (take(3) == jpeg.toList()) String(drop(3).toByteArray()) else String(this)

    @Before fun start() {
        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse {
                val path = request.path!!
                asked += "${request.method} $path ${request.body.readUtf8()}"
                return when {
                    path == "/cover" -> MockResponse().setBody("cover")
                    request.getHeader("x-api-key") != "key" -> MockResponse().setResponseCode(401)
                    path == "/api/albums" -> MockResponse().setBody("""[{"id":"${id("b")}","albumName":"Zoo","assetCount":2},{"id":"${id("a")}","albumName":"Beach"}]""")
                    path == "/api/search/random" && "takenAfter" in asked.last() -> MockResponse().setBody("[${ids("y1")}]")
                    path == "/api/search/random" -> MockResponse().setBody("[${ids("p1", "p2")}]")
                    path == "/api/search/smart" -> {
                        val query = Regex(""""query":"([^"]*)"""").find(asked.last())!!.groupValues[1]
                        MockResponse().setBody("""{"albums":{"items":[]},"assets":{"items":[${ids("$query-a", "$query-b", "p1")}]}}""")
                    }
                    path.startsWith("/api/assets/") ->
                        MockResponse().setBody(okio.Buffer().write(jpeg).writeUtf8(names[path.substringAfter("assets/").substringBefore("/")] ?: "?"))
                    else -> MockResponse().setResponseCode(404)
                }
            }
        }
        server.start()
        song = Json.decodeFromString<Song>("""{"id":"s","title":"s","coverUrl":"$url/cover"}""")
    }

    @After fun stop() = server.shutdown()

    private lateinit var song: Song

    private fun source() = PhotoSource(ApplicationProvider.getApplicationContext(), settings, music,
        playing = { song }, songs = { listOf(song) }, lyricsOf = { listOf("A boat on the river", "Rivers and boats and a red car") })

    @Test fun matchesTheSongsTitleAndLyrics() = runBlocking {
        settings.photoPlace = PhotoPlace.Immich
        settings.saveImmich(url, "key")
        settings.photoMatch = PhotoMatch.Words
        song = song.copy(title = "Harbour Lights (2011 Remaster)")
        val photos = source()
        val shown = List(8) { photos.next()!!.name() }
        // Matches take turns with random ones, and none comes twice.
        assertEquals(listOf("Harbour Lights-a", "p2", "Harbour Lights-b", "p1", "boat-a", "boat-b", "river-a", "river-b"), shown)
        assertTrue(asked.toString(), asked.none { "Remaster" in it })
    }

    @Test fun matchesTheSongsYearOrElseAnything() = runBlocking {
        settings.photoPlace = PhotoPlace.Immich
        settings.saveImmich(url, "key")
        settings.photoMatch = PhotoMatch.Year
        song = song.copy(year = 1968)
        assertEquals("y1", source().next()!!.name())
        assertTrue(asked.toString(), asked.any { "\"takenAfter\":\"1968-01-01" in it && "\"takenBefore\":\"1969-01-01" in it })
        song = song.copy(year = null)
        assertEquals("p1", source().next()!!.name())
    }

    @Test fun showsPhotosFromTheAlbumPicked() = runBlocking {
        settings.photoPlace = PhotoPlace.Immich
        settings.saveImmich(url, "key")
        assertEquals(listOf("Beach", "Zoo"), music.immichAlbums(url, "key").map { it.name })
        settings.saveImmichAlbum(id("a"))
        val photos = source()
        assertEquals(listOf("p1", "p2", "p1"), List(3) { photos.next()!!.name() })
        assertTrue(asked.toString(), asked.any { it.startsWith("POST /api/search/random") && "\"albumIds\":[\"${id("a")}\"]" in it && "\"type\":\"IMAGE\"" in it })
    }

    @Test fun showsPhotosFromJellyfinUntilItSaysNo() = runBlocking {
        val jellyfin = FakeJellyfin()
        try {
            settings.photoPlace = PhotoPlace.Jellyfin
            val photos = source()
            assertEquals("cover", String(photos.next()!!)) // not signed in
            val code = music.jellyfinStart(jellyfin.url, "Neptune")
            assertEquals(null, music.jellyfinCheck(code))
            jellyfin.approved = true
            settings.saveJellyfin(music.jellyfinCheck(code))
            settings.saveJellyfinAlbum("a1")
            assertEquals(listOf('1', '2', '1'), List(3) { photos.next()!!.last().toInt().toChar() })
            assertTrue(jellyfin.asked.toString(), jellyfin.asked.any { "includeItemTypes=Photo&" in it && "parentId=a1" in it })
            // It's still there next time the app opens.
            val again = Settings(ApplicationProvider.getApplicationContext(), object : Vault {
                override fun seal(text: String) = text
                override fun open(sealed: String) = sealed
            })
            assertEquals(settings.jellyfin, again.jellyfin)
            jellyfin.token = "another" // taken back on the server
            assertEquals("cover", String(photos.next()!!))
            assertEquals(null, settings.jellyfin)
        } finally { jellyfin.stop() }
    }

    @Test fun refusesAJellyfinWithoutHttpsAndAnAdministrator() = runBlocking {
        val plain = runCatching { music.jellyfinStart("http://192.168.1.10:8096", "TV") }.exceptionOrNull()
        assertTrue("$plain", plain is EngineException && "https" in plain.message!!)
        val jellyfin = FakeJellyfin().apply { approved = true; admin = true }
        try {
            val e = runCatching { music.jellyfinCheck(music.jellyfinStart(jellyfin.url, "TV")) }.exceptionOrNull()
            assertTrue("$e", "administrator" in e!!.message!!)
            assertEquals(null, jellyfin.token) // signed out again
        } finally { jellyfin.stop() }
    }

    @Test fun theImmichKeyOnlyGoesToItsOwnServerOverHttps() = runBlocking {
        for (address in listOf("http://192.168.1.10:2283", "http://127.0.0.1.example.com")) {
            val e = runCatching { music.immichAlbums(address, "key") }.exceptionOrNull()
            assertTrue("$e", "https" in e!!.message!!)
        }
        val moved = MockWebServer()
        moved.enqueue(MockResponse().setResponseCode(302).setHeader("Location", "$url/api/albums"))
        moved.start()
        try {
            val e = runCatching { music.immichAlbums(moved.url("/").toString().trimEnd('/'), "key") }.exceptionOrNull()
            assertTrue("$e", "another address" in e!!.message!!)
            assertTrue(asked.isEmpty())
        } finally { moved.shutdown() }
    }

    @Test fun showsCoversIfThePhotosCannotBeHad() = runBlocking {
        settings.photoPlace = PhotoPlace.Immich
        settings.saveImmich(url, "wrong")
        assertEquals("cover", String(source().next()!!))
        settings.photoPlace = PhotoPlace.Device // not allowed
        assertEquals("cover", String(source().next()!!))
    }
}

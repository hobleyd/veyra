package au.com.sharpblue.veyra.tv

import androidx.test.core.app.ApplicationProvider
import au.com.sharpblue.veyra.tv.core.EngineException
import au.com.sharpblue.veyra.tv.core.MusicService
import au.com.sharpblue.veyra.tv.core.PhotoPlace
import au.com.sharpblue.veyra.tv.core.Settings
import au.com.sharpblue.veyra.tv.core.Song
import au.com.sharpblue.veyra.tv.core.Vault
import au.com.sharpblue.veyra.tv.slideshow.Immich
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

    @Before fun start() {
        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse {
                val path = request.path!!
                asked += "${request.method} $path ${request.body.readUtf8()}"
                return when {
                    path == "/cover" -> MockResponse().setBody("cover")
                    request.getHeader("x-api-key") != "key" -> MockResponse().setResponseCode(401)
                    path == "/api/albums" -> MockResponse().setBody("""[{"id":"b","albumName":"Zoo","assetCount":2},{"id":"a","albumName":"Beach"}]""")
                    path == "/api/search/random" -> MockResponse().setBody("""[{"id":"p1"},{"id":"p2"}]""")
                    path.startsWith("/api/assets/") -> MockResponse().setBody("picture " + path.substringAfter("assets/").substringBefore("/"))
                    else -> MockResponse().setResponseCode(404)
                }
            }
        }
        server.start()
    }

    @After fun stop() = server.shutdown()

    private fun source() = Json.decodeFromString<Song>("""{"id":"s","title":"s","coverUrl":"$url/cover"}""").let { song ->
        PhotoSource(ApplicationProvider.getApplicationContext(), settings, music) { listOf(song) }
    }

    @Test fun showsPhotosFromTheAlbumPicked() = runBlocking {
        settings.photoPlace = PhotoPlace.Immich
        settings.saveImmich(url, "key")
        assertEquals(listOf("Beach", "Zoo"), Immich(url, "key").albums().map { it.albumName })
        settings.saveImmichAlbum("a")
        val photos = source()
        assertEquals(listOf("picture p1", "picture p2", "picture p1"), List(3) { String(photos.next()!!) })
        assertTrue(asked.toString(), asked.any { it.startsWith("POST /api/search/random") && "\"albumIds\":[\"a\"]" in it && "\"type\":\"IMAGE\"" in it })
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
            val e = runCatching { Immich(address, "key").albums() }.exceptionOrNull()
            assertTrue("$e", "https" in e!!.message!!)
        }
        val moved = MockWebServer()
        moved.enqueue(MockResponse().setResponseCode(302).setHeader("Location", "$url/api/albums"))
        moved.start()
        try {
            val e = runCatching { Immich(moved.url("/").toString().trimEnd('/'), "key").albums() }.exceptionOrNull()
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

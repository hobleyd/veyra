package au.com.sharpblue.veyra.tv

import androidx.test.core.app.ApplicationProvider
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
        PhotoSource(ApplicationProvider.getApplicationContext(), settings) { listOf(song) }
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

    @Test fun showsCoversIfThePhotosCannotBeHad() = runBlocking {
        settings.photoPlace = PhotoPlace.Immich
        settings.saveImmich(url, "wrong")
        assertEquals("cover", String(source().next()!!))
        settings.photoPlace = PhotoPlace.Device // not allowed
        assertEquals("cover", String(source().next()!!))
    }
}

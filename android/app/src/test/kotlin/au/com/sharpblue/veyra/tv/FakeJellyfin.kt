package au.com.sharpblue.veyra.tv

import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import okio.Buffer

/** As much of Jellyfin as the slideshow uses. */
class FakeJellyfin {
    private val server = MockWebServer()
    @Volatile var approved = false
    @Volatile var admin = false
    @Volatile var token: String? = null
    val asked: MutableList<String> = java.util.Collections.synchronizedList(mutableListOf())
    val url get() = server.url("/").toString().trimEnd('/')

    init {
        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse {
                val path = request.path!!
                asked += path
                val signedIn = token != null && "Token=\"$token\"" in request.getHeader("Authorization").orEmpty()
                return when {
                    path == "/QuickConnect/Initiate" -> json("""{"Authenticated":false,"Secret":"s","Code":"246810"}""")
                    path == "/QuickConnect/Connect?secret=s" -> json("""{"Authenticated":$approved,"Secret":"s","Code":"246810"}""")
                    path == "/Users/AuthenticateWithQuickConnect" -> {
                        token = "t0ken"
                        json("""{"AccessToken":"t0ken","User":{"Name":"Lounge","Policy":{"IsAdministrator":$admin}}}""")
                    }
                    !signedIn -> MockResponse().setResponseCode(401)
                    path == "/Sessions/Logout" -> { token = null; MockResponse().setResponseCode(204) }
                    path == "/UserViews" -> json("""{"Items":[{"Id":"f0","Name":"Family","CollectionType":"homevideos"}]}""")
                    "PhotoAlbum" in path -> json("""{"Items":[{"Id":"a1","Name":"Beach"}]}""")
                    "includeItemTypes=Photo&" in path -> json("""{"Items":[{"Id":"b1"},{"Id":"b2"}]}""")
                    path.startsWith("/Items/b") -> MockResponse().setBody(Buffer().write(JPEG + path[8].code.toByte()))
                    else -> MockResponse().setResponseCode(404)
                }
            }
        }
        server.start()
    }

    private fun json(body: String) = MockResponse().setBody(body)
    fun stop() = server.shutdown()

    companion object { val JPEG = byteArrayOf(-1, -40, -1) }
}

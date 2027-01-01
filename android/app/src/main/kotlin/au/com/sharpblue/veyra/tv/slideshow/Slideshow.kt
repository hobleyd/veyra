package au.com.sharpblue.veyra.tv.slideshow

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Color
import android.util.Base64
import android.view.ViewGroup
import android.webkit.JavascriptInterface
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.annotation.OptIn
import androidx.media3.common.util.UnstableApi
import androidx.webkit.WebViewAssetLoader
import au.com.sharpblue.veyra.tv.Graph
import au.com.sharpblue.veyra.tv.core.PhotoMatch
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.encodeToJsonElement
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import java.io.ByteArrayInputStream
import java.util.concurrent.ConcurrentHashMap
import androidx.compose.runtime.snapshotFlow

/**
 * The slideshow's page (assets/slideshow/tv.html), which draws the same
 * effects as the iPhone. This feeds it the song, the sound's levels, the
 * lyrics and the photos. Nothing is loaded from outside the app.
 */
@SuppressLint("SetJavaScriptEnabled", "ViewConstructor")
@OptIn(UnstableApi::class)
class Slideshow(context: Context, private val graph: Graph) : WebView(context) {
    private val scope = CoroutineScope(Dispatchers.Main + SupervisorJob())
    private val photos = ConcurrentHashMap<String, ByteArray>()
    private val player = graph.player
    private val settings = graph.settings
    private val source = PhotoSource(context, settings, graph.music, playing = { player.current }, songs = { player.queue.items })
    private var photoCount = 0
    private var sending = false

    init {
        // Without this it's WRAP_CONTENT, and the page, being all height: 100%,
        // gets a viewport with no height: the lyrics were centred on the top edge.
        layoutParams = ViewGroup.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT)
        setBackgroundColor(Color.BLACK)
        isFocusable = false
        getSettings().javaScriptEnabled = true
        addJavascriptInterface(Page(), "Android")
        val assets = WebViewAssetLoader.Builder()
            .addPathHandler("/assets/", WebViewAssetLoader.AssetsPathHandler(context))
            .addPathHandler("/photo/") { name ->
                photos.remove(name)?.let { WebResourceResponse("image/*", null, ByteArrayInputStream(it)) }
            }
            .build()
        webViewClient = object : WebViewClient() {
            override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse =
                assets.shouldInterceptRequest(request.url) ?: WebResourceResponse("text/plain", "utf-8", 404, "Not found", emptyMap(), null)

            override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest) = true
        }
        loadUrl("$ORIGIN/assets/slideshow/tv.html")
    }

    /** What the page can ask for. Called on a WebView thread. */
    private inner class Page {
        @JavascriptInterface fun ready() { post(::start) }
        @JavascriptInterface fun wantPhotos(count: Int) { post { sendPhotos(count.coerceIn(1, 5)) } }
    }

    private fun tell(what: String, vararg args: Any) =
        evaluateJavascript("veyra.$what(${args.joinToString(",")})", null)

    private fun quoted(s: String) = JsonPrimitive(s).toString()

    private fun start() {
        player.leveller.levels.wanted = true
        scope.launch {
            snapshotFlow { listOf(settings.effect, settings.strength, settings.secondsPerPhoto, settings.showsLyrics) }.collect {
                tell("settings", buildJsonObject {
                    put("effect", settings.effect.name)
                    put("intensity", settings.strength / 10.0)
                    put("seconds", settings.secondsPerPhoto)
                    put("lyrics", settings.showsLyrics)
                })
            }
        }
        scope.launch {
            snapshotFlow { player.current?.id to settings.showsLyrics }.distinctUntilChanged().collect { (_, wantsLyrics) -> song(wantsLyrics) }
        }
        scope.launch {
            var first = true
            // (And each new song, when the photos are to go with it.)
            snapshotFlow {
                listOf(settings.photoPlace, settings.immichUrl, settings.immichAlbum, settings.jellyfin, settings.jellyfinAlbum, settings.photoMatch,
                       player.current?.id.takeIf { settings.photoMatch != PhotoMatch.Off })
            }.distinctUntilChanged().collect {
                if (!first) tell("clearPhotos")
                first = false
            }
        }
        scope.launch {
            while (true) {
                sendLevels()
                tell("position", player.time, player.isPlaying)
                delay(200)
            }
        }
    }

    private var told: String? = null
    private fun song(wantsLyrics: Boolean) {
        val song = player.current ?: return
        if (told != song.id) {
            told = song.id
            tell("song", JsonObject(graph.music.json.encodeToJsonElement(song).let { it as JsonObject }.filterKeys { it in ABOUT }))
        }
        if (wantsLyrics) scope.launch {
            val lines = runCatching { graph.music.lyrics(song).lines }.getOrNull() ?: return@launch
            tell("lyrics", quoted(song.id), graph.music.json.encodeToJsonElement(lines))
        }
    }

    private fun sendLevels() {
        val id = told ?: return
        val pieces = player.leveller.levels.take()
        var i = 0
        while (i < pieces.size) {
            // Runs without a gap go together.
            var end = i + 1
            while (end < pieces.size && pieces[end].index == pieces[end - 1].index + 1) end++
            val bytes = ByteArray((end - i) * 3) { pieces[i + it / 3].bytes[it % 3] }
            tell("levels", quoted(id), pieces[i].index, quoted(Base64.encodeToString(bytes, Base64.NO_WRAP)))
            i = end
        }
    }

    private fun sendPhotos(count: Int) {
        if (sending) return
        sending = true
        scope.launch {
            try {
                repeat(count) {
                    val picture = source.next() ?: return@repeat
                    val name = "${++photoCount}"
                    photos[name] = picture
                    tell("photo", quoted("$ORIGIN/photo/$name"))
                }
            } finally {
                sending = false
            }
        }
    }

    fun close() {
        player.leveller.levels.wanted = false
        scope.cancel()
        photos.clear()
        destroy()
    }

    private companion object {
        const val ORIGIN = "https://appassets.androidplatform.net"
        val ABOUT = setOf("id", "title", "artist", "album", "duration")
    }
}

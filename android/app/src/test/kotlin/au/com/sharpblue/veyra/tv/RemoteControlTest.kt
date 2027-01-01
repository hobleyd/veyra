package au.com.sharpblue.veyra.tv

import android.graphics.Bitmap
import android.graphics.Canvas
import android.os.Looper
import android.view.KeyEvent
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.compose.ui.semantics.getOrNull
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.hasAnyDescendant
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasTestTag
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.isFocused
import androidx.compose.ui.test.isRoot
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onLast
import androidx.compose.ui.test.performKeyInput
import androidx.compose.ui.test.performTextReplacement
import androidx.compose.ui.test.pressKey
import androidx.test.platform.app.InstrumentationRegistry
import au.com.sharpblue.veyra.tv.core.ServerSettings
import au.com.sharpblue.veyra.tv.core.Vault
import org.junit.AfterClass
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.BeforeClass
import org.junit.Rule
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.shadows.ShadowDialog
import java.io.File
import java.net.ServerSocket
import java.net.URL
import java.nio.ByteBuffer
import java.time.Duration

/** Robolectric has no keystore. */
class TestApp : VeyraApp() {
    override val graph by lazy {
        Graph(this, object : Vault {
            override fun seal(text: String) = text
            override fun open(sealed: String) = sealed
        })
    }
}

/**
 * Uses the app as someone with a remote does: the real screens and the real
 * engine, against tools/mock_airsonic.py, pressing only the remote's buttons.
 */
@OptIn(ExperimentalTestApi::class)
@RunWith(RobolectricTestRunner::class)
@Config(application = TestApp::class, qualifiers = "w960dp-h540dp-land-television-xhdpi")
class RemoteControlTest {
    @get:Rule val rule = createAndroidComposeRule<MainActivity>()
    private val graph get() = (rule.activity.application as VeyraApp).graph

    @Before fun aRemoteNotATouchscreen() {
        InstrumentationRegistry.getInstrumentation().setInTouchMode(false)
        // Robolectric's native code aborts if a player's thread is the first
        // to hand it a buffer.
        Bitmap.createBitmap(1, 1, Bitmap.Config.ARGB_8888).copyPixelsToBuffer(ByteBuffer.allocateDirect(4))
    }

    private fun press(key: Key) {
        rule.onAllNodes(isRoot()).onLast().performKeyInput { pressKey(key) }
        rule.waitForIdle()
    }

    /** (Key presses above go to Compose, and Back is Android's.) */
    private fun back() {
        rule.runOnUiThread { rule.activity.onBackPressedDispatcher.onBackPressed() }
        rule.waitForIdle()
    }

    /** One of the remote's play, pause and skip buttons. */
    private fun mediaButton(code: Int) {
        rule.runOnUiThread { rule.activity.dispatchKeyEvent(KeyEvent(KeyEvent.ACTION_DOWN, code)); rule.activity.dispatchKeyEvent(KeyEvent(KeyEvent.ACTION_UP, code)) }
        rule.waitForIdle()
    }

    private fun waitFor(what: String, check: () -> Boolean) {
        try { rule.waitUntil(15_000) { shadowOf(Looper.getMainLooper()).idleFor(Duration.ofMillis(20)); check() } } catch (e: Throwable) {
            picture("failed ${what.filter(Char::isLetterOrDigit)}")
            throw AssertionError("waited for: $what. Focus is on ${focus()}. ${graph.sync.status} ${graph.sync.lastError} ${graph.player.error}", e)
        }
    }

    private fun focus() = rule.onAllNodes(isFocused()).fetchSemanticsNodes().joinToString { it.config.getOrNull(SemanticsProperties.Text)?.joinToString("/") ?: it.config.getOrNull(SemanticsProperties.ContentDescription)?.joinToString() ?: "?" }
    private fun shows(text: String) = rule.onAllNodes(hasText(text, substring = true)).fetchSemanticsNodes().isNotEmpty()
    private fun waitForText(text: String) = waitFor("“$text”") { shows(text) }
    private fun on(text: String) = rule.onAllNodes(isFocused() and (hasText(text, substring = true) or hasContentDescription(text, substring = true) or hasAnyDescendant(hasText(text, substring = true)))).fetchSemanticsNodes().isNotEmpty()
    private fun waitForFocus(text: String) = waitFor("focus on “$text”") { on(text) }

    /** Presses [key] until [text] has the focus, as a person would. */
    private fun go(key: Key, text: String) {
        repeat(25) { if (on(text)) return; press(key) }
        picture("failed ${text.filter(Char::isLetterOrDigit)}")
        throw AssertionError("couldn't reach “$text”. Focus is on ${focus()}")
    }

    private fun picture(name: String) {
        val dir = File(System.getProperty("veyra.screenshots")!!).apply { mkdirs() }
        val dialog = ShadowDialog.getLatestDialog()?.takeIf { it.isShowing }?.window?.decorView
        val image = if (dialog == null) rule.onAllNodes(isRoot()).onLast().captureToImage().asAndroidBitmap()
            else Bitmap.createBitmap(dialog.width, dialog.height, Bitmap.Config.ARGB_8888).also { b -> rule.runOnUiThread { dialog.draw(Canvas(b)) } }
        File(dir, "$name.png").outputStream().use { image.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }

    private fun connect() {
        rule.runOnUiThread {
            graph.settings.showsLyrics = false // (which would ask LRCLIB)
            val server = ServerSettings("http://127.0.0.1:$port", "me", "secret")
            graph.settings.saveServer(server)
            graph.configure(server)
        }
    }

    private fun onTab(name: String) = rule.onAllNodes(isFocused() and hasTestTag("tab $name")).fetchSemanticsNodes().isNotEmpty()

    private fun openTab(name: String) {
        waitFor("something to have the focus") { rule.onAllNodes(isFocused()).fetchSemanticsNodes().isNotEmpty() }
        val order = listOf("Library", "Server", "Search", "Sync", "Settings")
        repeat(8) { if (order.none(::onTab)) press(Key.DirectionLeft) }
        val at = order.indexOfFirst(::onTab)
        if (at < 0) { picture("failed"); throw AssertionError("couldn't reach the tabs. Focus is on ${focus()}") }
        val steps = order.indexOf(name) - at
        repeat(kotlin.math.abs(steps)) { press(if (steps > 0) Key.DirectionDown else Key.DirectionUp) }
        press(Key.DirectionCenter)
        waitFor("the screen to take the focus") { order.none(::onTab) }
    }

    @Test fun setsUpTheServerWithTheRemote() {
        waitForFocus("Server address")
        picture("settings")
        for ((line, text) in listOf("Server address" to "http://127.0.0.1:$port", "Username" to "me", "Password" to "secret")) {
            go(Key.DirectionDown, line)
            press(Key.DirectionCenter)
            rule.onNode(hasSetTextAction()).performTextReplacement(text)
            if (line == "Password") picture("typing")
            press(Key.DirectionDown)
            waitForFocus("Done")
            press(Key.DirectionCenter)
            waitForFocus(line)
        }
        go(Key.DirectionDown, "Save and Test")
        press(Key.DirectionCenter)
        waitForText("Connected")
        assertEquals("secret", graph.settings.server.password)
    }

    @Test fun playsAnAlbumAndComesBackToIt() {
        connect()
        openTab("Server")
        waitForFocus("Artists")
        picture("server")
        go(Key.DirectionDown, "Albums")
        press(Key.DirectionCenter)
        waitForFocus("Parallel Lines")
        Thread.sleep(300) // covers
        picture("albums")
        press(Key.DirectionRight)
        waitForFocus("Autoamerican")
        press(Key.DirectionCenter)
        waitForFocus("Play")
        picture("album")
        go(Key.DirectionDown, "Rapture")
        press(Key.DirectionCenter)
        waitFor("the song picked") { graph.player.current?.title == "Rapture" && graph.player.isPlaying }
        waitForFocus("Pause")
        picture("nowPlaying")
        press(Key.DirectionCenter)
        waitFor("a pause") { !graph.player.isPlaying }
        press(Key.DirectionLeft)
        press(Key.DirectionCenter) // previous
        waitFor("the one before") { graph.player.current?.title == "The Tide Is High" }
        mediaButton(KeyEvent.KEYCODE_MEDIA_PAUSE) // or it may end meanwhile
        waitFor("a pause") { !graph.player.isPlaying }
        go(Key.DirectionRight, "Queue")
        press(Key.DirectionCenter)
        waitForFocus("The Tide Is High")
        picture("queue")
        back()
        waitForFocus("Play")
        back()
        waitForFocus("Rapture")
        back()
        waitForFocus("Autoamerican")
    }

    @Test fun songsFollowOnAndAreCountedAsPlayed() {
        connect()
        openTab("Server")
        go(Key.DirectionDown, "Albums")
        press(Key.DirectionCenter)
        waitForFocus("Parallel Lines")
        press(Key.DirectionCenter)
        waitForFocus("Play")
        graph.player.leveller.levels.wanted = true
        press(Key.DirectionCenter)
        waitFor("the first song") { graph.player.current?.title == "Hanging on the Telephone" && graph.player.time > 0.5 }
        waitFor("the second to follow") { graph.player.current?.title == "Heart of Glass" }
        waitFor("it to play") { graph.player.isPlaying && graph.player.exo.isPlaying && graph.player.time > 0.5 }
        mediaButton(KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE)
        waitFor("a pause") { !graph.player.isPlaying && !graph.player.exo.playWhenReady }
        mediaButton(KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE)
        waitFor("the end") { !graph.player.isPlaying }
        assertEquals("Heart of Glass", graph.player.current?.title)
        // Measured as they played: both songs' levels, each from its start.
        val levels = graph.player.leveller.levels.take()
        assertTrue(levels.count { it.index == 0 } >= 2) // (and again, once it rewinds at the end)
        waitFor("both to be counted") { URL("http://127.0.0.1:$port/rest/played").readText().let { "s1" in it && "s2" in it } }
    }

    @Test fun skippingKeepsPlaying() {
        connect()
        openTab("Server")
        go(Key.DirectionDown, "Playlists")
        press(Key.DirectionCenter)
        waitForFocus("Car Mix")
        press(Key.DirectionCenter)
        waitForFocus("Shuffle")
        press(Key.DirectionCenter)
        waitFor("a song") { graph.player.exo.isPlaying && graph.player.time > 0.2 }
        val first = graph.player.current
        mediaButton(KeyEvent.KEYCODE_MEDIA_NEXT)
        waitFor("the next song to play") { graph.player.current != first && graph.player.exo.isPlaying && graph.player.isPlaying }
        // All three play before any comes round again.
        val heard = mutableSetOf(first!!.id, graph.player.current!!.id)
        mediaButton(KeyEvent.KEYCODE_MEDIA_NEXT)
        waitFor("the third") { heard.add(graph.player.current!!.id) }
        val third = graph.player.current!!.id
        mediaButton(KeyEvent.KEYCODE_MEDIA_NEXT)
        waitFor("a new cycle") { graph.player.current!!.id != third && graph.player.exo.isPlaying }
        assertEquals(3, heard.size)
    }

    @Test fun holdingASongOffersMore() {
        connect()
        openTab("Server")
        go(Key.DirectionDown, "Playlists")
        press(Key.DirectionCenter)
        waitForFocus("Car Mix")
        press(Key.DirectionCenter)
        waitForFocus("Shuffle")
        press(Key.DirectionDown)
        waitForFocus("Heart of Glass")
        rule.onAllNodes(isRoot()).onLast().performKeyInput { keyDown(Key.DirectionCenter); advanceEventTime(1_500); keyUp(Key.DirectionCenter) }
        waitForText("Play Next")
        picture("menu")
    }

    @Test fun syncsAnAlbumAndPlaysItFromTheTV() {
        connect()
        openTab("Search")
        waitForFocus("Search the server")
        press(Key.DirectionCenter)
        rule.onNode(hasSetTextAction()).performTextReplacement("remain")
        press(Key.DirectionDown)
        press(Key.DirectionCenter)
        waitForText("Remain in Light")
        picture("search")
        go(Key.DirectionDown, "Remain in Light")
        press(Key.DirectionCenter)
        waitForFocus("Play")
        go(Key.DirectionLeft, "Sync to TV")
        press(Key.DirectionCenter)
        waitFor("the sync") { !graph.sync.status.running && graph.sync.items.values.any { it.songCount > 0 && it.downloaded == it.songCount } }
        waitForText("Synced")
        openTab("Sync")
        waitForText("2 songs on this TV")
        picture("sync")
        openTab("Library")
        waitForText("2 songs")
        picture("library")
        go(Key.DirectionDown, "Songs")
        press(Key.DirectionCenter)
        waitForFocus("Shuffle")
        press(Key.DirectionCenter)
        waitFor("a downloaded song") { graph.player.current?.isDownloaded == true && graph.player.isPlaying }
        waitFor("its waveform") { graph.player.analysis != null }
        waitForFocus("Pause")
        picture("waveform")
        go(Key.DirectionUp, "Position")
        press(Key.DirectionRight)
    }

    @Test fun opensTheSlideshow() {
        connect()
        openTab("Settings")
        go(Key.DirectionDown, "Photo Slideshow")
        press(Key.DirectionCenter)
        waitForFocus("Open When Music Plays")
        picture("slideshowSettings")
        go(Key.DirectionDown, "Effect")
        press(Key.DirectionCenter)
        waitForText("Kaleidoscope")
        go(Key.DirectionDown, "Echoes")
        press(Key.DirectionCenter)
        waitFor("the effect") { graph.settings.effect.name == "echoes" }
        openTab("Server")
        go(Key.DirectionDown, "Albums")
        press(Key.DirectionCenter)
        waitForFocus("Parallel Lines")
        press(Key.DirectionCenter)
        waitForFocus("Play")
        press(Key.DirectionCenter)
        waitForFocus("Pause")
        go(Key.DirectionRight, "Photo slideshow")
        press(Key.DirectionCenter)
        waitFor("the slideshow") { rule.onAllNodes(hasTestTag("slideshow")).fetchSemanticsNodes().isNotEmpty() }
        press(Key.DirectionCenter)
        waitForFocus("Pause")
        picture("slideshowControls")
        back()
        back()
        waitFor("no slideshow") { rule.onAllNodes(hasTestTag("slideshow")).fetchSemanticsNodes().isEmpty() }
        waitForFocus("Pause")
    }

    @Test fun signsInToJellyfinWithACode() {
        val jellyfin = FakeJellyfin()
        try {
            connect()
            openTab("Settings")
            go(Key.DirectionDown, "Photo Slideshow")
            press(Key.DirectionCenter)
            waitForFocus("Open When Music Plays")
            go(Key.DirectionDown, "Show")
            press(Key.DirectionCenter)
            go(Key.DirectionDown, "Jellyfin server")
            press(Key.DirectionCenter)
            waitForText("Jellyfin address")
            go(Key.DirectionDown, "Jellyfin address")
            press(Key.DirectionCenter)
            rule.onNode(hasSetTextAction()).performTextReplacement(jellyfin.url)
            press(Key.DirectionDown)
            press(Key.DirectionCenter)
            go(Key.DirectionDown, "Sign In")
            picture("jellyfin")
            press(Key.DirectionCenter)
            waitForText("246810")
            picture("jellyfinCode")
            jellyfin.approved = true
            waitForText("Signed in as Lounge")
            waitFor("the focus to stay") { rule.onAllNodes(isFocused()).fetchSemanticsNodes().isNotEmpty() }
            go(Key.DirectionUp, "Album")
            press(Key.DirectionCenter)
            go(Key.DirectionDown, "Beach")
            press(Key.DirectionCenter)
            waitFor("the album") { graph.settings.jellyfinAlbum == "a1" }
            picture("jellyfinSignedIn")
            go(Key.DirectionDown, "Sign Out")
            press(Key.DirectionCenter)
            waitForText("Signed out.")
            assertEquals(null, graph.settings.jellyfin)
            assertEquals(null, jellyfin.token)
        } finally { jellyfin.stop() }
    }

    @Test fun makesASmartList() {
        connect()
        openTab("Server")
        go(Key.DirectionDown, "Smart Lists")
        press(Key.DirectionCenter)
        waitForText("Looked up again")
        go(Key.DirectionUp, "New")
        press(Key.DirectionCenter)
        waitForFocus("Name")
        press(Key.DirectionCenter)
        rule.onNode(hasSetTextAction()).performTextReplacement("Rock")
        press(Key.DirectionDown)
        press(Key.DirectionCenter)
        go(Key.DirectionDown, "Sync to this TV")
        press(Key.DirectionCenter)
        go(Key.DirectionDown, "4 songs")
        press(Key.DirectionCenter)
        picture("smartEditor")
        go(Key.DirectionUp, "Save")
        press(Key.DirectionCenter)
        waitForText("Looked up again")
        go(Key.DirectionDown, "Rock")
        press(Key.DirectionCenter)
        waitForText("4 songs")
    }

    companion object {
        private var port = 0
        private lateinit var server: Process

        @JvmStatic @BeforeClass fun startServer() {
            port = ServerSocket(0).use { it.localPort }
            val script = File(System.getProperty("veyra.repo")!!, "tools/mock_airsonic.py")
            server = ProcessBuilder("python3", script.path, "$port").redirectErrorStream(true).redirectOutput(File("/dev/null")).start()
            val until = System.nanoTime() + 20_000_000_000
            while (runCatching { URL("http://127.0.0.1:$port/rest/ping").readText() }.isFailure) {
                check(System.nanoTime() < until && server.isAlive) { "the mock server didn't start" }
                Thread.sleep(100)
            }
        }

        @JvmStatic @AfterClass fun stopServer() { server.destroy() }
    }
}

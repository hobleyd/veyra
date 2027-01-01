package au.com.sharpblue.veyra.tv.ui

import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshots.SnapshotStateList
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.runtime.withFrameNanos
import androidx.compose.ui.Modifier
import androidx.compose.ui.composed
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import au.com.sharpblue.veyra.tv.Graph
import au.com.sharpblue.veyra.tv.core.Album
import au.com.sharpblue.veyra.tv.core.AlbumListType
import au.com.sharpblue.veyra.tv.core.Artist
import au.com.sharpblue.veyra.tv.core.Playlist
import au.com.sharpblue.veyra.tv.core.SmartList
import au.com.sharpblue.veyra.tv.core.SmartRule
import au.com.sharpblue.veyra.tv.core.SyncItem

val LocalGraph = staticCompositionLocalOf<Graph> { error("no graph") }
val LocalNav = staticCompositionLocalOf<Nav> { error("no nav") }

enum class Tab(val title: String) { Library("Library"), Server("Server"), Search("Search"), Sync("Sync"), Settings("Settings") }

sealed interface Screen {
    data class Root(val tab: Tab) : Screen
    // On the TV
    data class LibraryItems(val kind: String, val title: String) : Screen
    data class LibraryItemSongs(val item: SyncItem) : Screen
    data object LibraryArtists : Screen
    data class LibraryArtist(val artist: Artist) : Screen
    data object LibraryAlbums : Screen
    data class LibraryAlbum(val album: Album) : Screen
    data object LibrarySongs : Screen
    // On the server
    data object ServerArtists : Screen
    data class ServerArtist(val artist: Artist) : Screen
    data class ServerAlbums(val type: AlbumListType, val genre: String? = null) : Screen
    data class ServerAlbum(val album: Album) : Screen
    data object ServerPlaylists : Screen
    data class ServerPlaylist(val playlist: Playlist) : Screen
    data object Genres : Screen
    data object SmartLists : Screen
    data class SmartListSongs(val list: SmartList) : Screen
    data class SmartEditor(val id: Int?, val name: String, val rule: SmartRule) : Screen
    data object SlideshowSettings : Screen
}

/** A screen that's open, and which of its items had the focus. */
class Entry(val screen: Screen, val id: Int) {
    var lastFocus: String? = null
    /** Whether an item still has to be given the focus. */
    var wantsFocus by mutableStateOf(true)
    /** How many of its lists are still loading. */
    var loading = 0
    private var kept: Any? = null

    /** Something that lasts as long as the screen is open, covered or not. */
    @Suppress("UNCHECKED_CAST")
    fun <T : Any> keep(make: () -> T): T = kept as T? ?: make().also { kept = it }
}

enum class Overlay { NowPlaying, Slideshow }

/** Where the app is: a stack of screens for each tab, and what covers them. */
class Nav(start: Tab) {
    private var ids = 0
    private val stacks: Map<Tab, SnapshotStateList<Entry>> =
        Tab.entries.associateWith { mutableStateListOf(Entry(Screen.Root(it), ids++)) }
    var tab by mutableStateOf(start)
        private set
    val overlays = mutableStateListOf<Overlay>()
    val entry get() = stacks.getValue(tab).last()
    val depth get() = stacks.getValue(tab).size

    fun open(screen: Screen) { stacks.getValue(tab) += Entry(screen, ids++) }

    fun back() {
        val stack = stacks.getValue(tab)
        if (stack.size > 1) stack.removeAt(stack.lastIndex)
        entry.wantsFocus = true
    }

    /** Picking the tab that's open goes back to its first screen. */
    fun pick(tab: Tab) {
        if (tab == this.tab) stacks.getValue(tab).run { while (size > 1) removeAt(lastIndex) }
        this.tab = tab
        entry.wantsFocus = true
    }

    fun show(overlay: Overlay) { if (overlay !in overlays) overlays += overlay }
    fun hide(overlay: Overlay) {
        overlays -= overlay
        if (overlays.isEmpty()) entry.wantsFocus = true
    }
}

val LocalEntry = compositionLocalOf<Entry?> { null }

/**
 * Remembers that the item called [key] had the focus, and gives it back when
 * its screen returns. [first]: takes the focus the first time it opens.
 */
fun Modifier.remembersFocus(key: String, first: Boolean = false): Modifier = composed {
    val entry = LocalEntry.current ?: return@composed this
    val requester = remember { FocusRequester() }
    val mine = entry.wantsFocus && (entry.lastFocus == key || entry.lastFocus == null && first)
    LaunchedEffect(mine) {
        if (mine) {
            withFrameNanos {} // once it has been laid out
            if (runCatching { requester.requestFocus() }.isSuccess) entry.wantsFocus = false
        }
    }
    focusRequester(requester).onFocusChanged {
        if (it.hasFocus) {
            entry.lastFocus = key
            entry.wantsFocus = false
        }
    }
}

/** Something has to have the focus, or the remote does nothing: if the item
 *  that had it is gone, the first one that can takes it. */
@Composable
fun FocusFallback(entry: Entry, content: FocusRequester, ready: Boolean) {
    LaunchedEffect(entry, entry.wantsFocus, ready) {
        if (entry.wantsFocus && ready) {
            kotlinx.coroutines.delay(400)
            // What's coming may be what should have it. (But not for ever.)
            var waits = 0
            while (entry.wantsFocus && entry.loading > 0 && waits++ < 50) kotlinx.coroutines.delay(100)
            if (waits > 0) kotlinx.coroutines.delay(400)
            if (entry.wantsFocus) {
                runCatching { content.requestFocus() }
                entry.wantsFocus = false
            }
        }
    }
}

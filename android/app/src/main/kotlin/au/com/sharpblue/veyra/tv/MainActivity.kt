package au.com.sharpblue.veyra.tv

import android.os.Bundle
import android.view.KeyEvent
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.compose.foundation.focusGroup
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Dns
import androidx.compose.material.icons.filled.LibraryMusic
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material.icons.filled.Sync
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.key
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusDirection
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusProperties
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.tv.material3.Icon
import androidx.tv.material3.ListItem
import androidx.tv.material3.ListItemDefaults
import androidx.tv.material3.MaterialTheme
import androidx.tv.material3.Surface
import androidx.tv.material3.SurfaceDefaults
import androidx.tv.material3.Text
import au.com.sharpblue.veyra.tv.ui.*
import kotlinx.coroutines.flow.drop

class MainActivity : ComponentActivity() {
    private val graph by lazy { (application as VeyraApp).graph }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContent { VeyraTV(graph) }
        if (savedInstanceState == null) graph.sync.autoStart()
    }

    /** The remote's own buttons, whatever has the focus. */
    override fun onKeyDown(keyCode: Int, event: KeyEvent): Boolean {
        val player = graph.player
        when (keyCode) {
            KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE, KeyEvent.KEYCODE_HEADSETHOOK -> player.toggle()
            KeyEvent.KEYCODE_MEDIA_PLAY -> player.resume()
            KeyEvent.KEYCODE_MEDIA_PAUSE, KeyEvent.KEYCODE_MEDIA_STOP -> player.pause()
            KeyEvent.KEYCODE_MEDIA_NEXT -> player.next()
            KeyEvent.KEYCODE_MEDIA_PREVIOUS -> player.previous()
            KeyEvent.KEYCODE_MEDIA_FAST_FORWARD -> player.seek(player.time + 15)
            KeyEvent.KEYCODE_MEDIA_REWIND -> player.seek(player.time - 15)
            else -> return super.onKeyDown(keyCode, event)
        }
        return true
    }
}

@Composable
fun VeyraTV(graph: Graph) {
    val nav = remember { Nav(if (!graph.settings.server.isComplete) Tab.Settings else Tab.Library) }
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    MaterialTheme(veyraColors) {
        CompositionLocalProvider(LocalGraph provides graph, LocalNav provides nav) {
            Surface(Modifier.fillMaxSize(), colors = SurfaceDefaults.colors(MaterialTheme.colorScheme.surface, MaterialTheme.colorScheme.onSurface)) {
                // Underneath what covers it, it keeps its place but can't
                // take the focus.
                val covered = nav.overlays.isNotEmpty()
                Row(Modifier.fillMaxSize().focusProperties { onEnter = { if (covered) cancelFocusChange() } }.focusGroup()) {
                    Rail(nav, graph)
                    Screens(nav, covered)
                }
                when (nav.overlays.lastOrNull()) {
                    Overlay.NowPlaying -> NowPlayingScreen()
                    Overlay.Slideshow -> SlideshowScreen()
                    null -> {}
                }
            }
        }
    }
    LaunchedEffect(Unit) {
        snapshotFlow { graph.player.isPlaying }.drop(1).collect { playing ->
            if (playing && graph.settings.opensWithMusic && lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED)) nav.show(Overlay.Slideshow)
        }
    }
}

@Composable
private fun Rail(nav: Nav, graph: Graph) {
    val icons = mapOf(Tab.Library to Icons.Default.LibraryMusic, Tab.Server to Icons.Default.Dns, Tab.Search to Icons.Default.Search,
                      Tab.Sync to Icons.Default.Sync, Tab.Settings to Icons.Default.Settings)
    val colors = ListItemDefaults.colors(
        focusedContainerColor = MaterialTheme.colorScheme.primary, focusedContentColor = MaterialTheme.colorScheme.onPrimary,
        selectedContainerColor = MaterialTheme.colorScheme.secondaryContainer, selectedContentColor = MaterialTheme.colorScheme.primary,
        focusedSelectedContainerColor = MaterialTheme.colorScheme.primary, focusedSelectedContentColor = MaterialTheme.colorScheme.onPrimary,
    )
    // Coming from the screen always lands on its own tab.
    val here = remember { FocusRequester() }
    Column(Modifier.width(200.dp).fillMaxHeight().padding(start = 24.dp, top = 27.dp, bottom = 27.dp)
        .focusProperties { onEnter = { if (requestedFocusDirection == FocusDirection.Left) here.requestFocus() } }.focusGroup(), Arrangement.spacedBy(4.dp)) {
        Text("Veyra", Modifier.padding(start = 16.dp, bottom = 14.dp), style = MaterialTheme.typography.headlineSmall, color = MaterialTheme.colorScheme.primary)
        Tab.entries.forEach { tab ->
            ListItem(
                modifier = (if (nav.tab == tab) Modifier.focusRequester(here) else Modifier).testTag("tab ${tab.title}"),
                selected = nav.tab == tab, onClick = { nav.pick(tab) }, colors = colors, scale = ListItemDefaults.scale(focusedScale = 1f),
                headlineContent = { Text(tab.title) }, leadingContent = { Icon(icons.getValue(tab), null, Modifier.size(22.dp)) },
            )
        }
        Spacer(Modifier.weight(1f))
        graph.player.current?.let { song ->
            ListItem(
                selected = false, onClick = { nav.show(Overlay.NowPlaying) }, colors = colors, scale = ListItemDefaults.scale(focusedScale = 1f),
                leadingContent = { Cover(song.coverPath, song.coverUrl, Modifier.size(36.dp)) },
                headlineContent = { Text(song.title, maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.bodyMedium) },
                supportingContent = { Text(if (graph.player.isPlaying) "Playing" else "Paused", maxLines = 1) },
            )
        }
    }
}

@Composable
private fun Screens(nav: Nav, covered: Boolean) {
    val entry = nav.entry
    val states = rememberSaveableStateHolder()
    val content = remember { FocusRequester() }
    BackHandler(nav.depth > 1 && !covered) { nav.back() }
    Box(Modifier.fillMaxWidth().fillMaxHeight().focusRequester(content).focusGroup(), Alignment.TopStart) {
        states.SaveableStateProvider(entry.id) {
            CompositionLocalProvider(LocalEntry provides entry) {
                key(entry.id) { Show(entry.screen) }
            }
        }
    }
    FocusFallback(entry, content, ready = !covered)
}

@Composable
private fun Show(s: Screen) = when (s) {
    is Screen.Root -> when (s.tab) {
        Tab.Library -> LibraryScreen()
        Tab.Server -> ServerScreen()
        Tab.Search -> SearchScreen()
        Tab.Sync -> SyncScreen()
        Tab.Settings -> SettingsScreen()
    }
    is Screen.LibraryItems -> LibraryItemsScreen(s.kind, s.title)
    is Screen.LibraryItemSongs -> LibraryItemSongsScreen(s.item)
    Screen.LibraryArtists -> LibraryArtistsScreen()
    is Screen.LibraryArtist -> LibraryArtistScreen(s.artist)
    Screen.LibraryAlbums -> LibraryAlbumsScreen()
    is Screen.LibraryAlbum -> LibraryAlbumScreen(s.album)
    Screen.LibrarySongs -> LibrarySongsScreen()
    Screen.ServerArtists -> ServerArtistsScreen()
    is Screen.ServerArtist -> ServerArtistScreen(s.artist)
    is Screen.ServerAlbums -> ServerAlbumsScreen(s.type, s.genre)
    is Screen.ServerAlbum -> ServerAlbumScreen(s.album)
    Screen.ServerPlaylists -> ServerPlaylistsScreen()
    is Screen.ServerPlaylist -> ServerPlaylistScreen(s.playlist)
    Screen.Genres -> GenresScreen()
    Screen.SmartLists -> SmartListsScreen()
    is Screen.SmartListSongs -> SmartListSongsScreen(s.list)
    is Screen.SmartEditor -> SmartEditorScreen(s)
    Screen.SlideshowSettings -> SlideshowSettingsScreen()
}

package au.com.sharpblue.veyra.tv.ui

import androidx.compose.foundation.focusGroup
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.itemsIndexed
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.QueueMusic
import androidx.compose.material.icons.filled.Album
import androidx.compose.material.icons.filled.AutoAwesome
import androidx.compose.material.icons.filled.Category
import androidx.compose.material.icons.filled.Mic
import androidx.compose.material.icons.filled.MusicNote
import androidx.compose.material.icons.filled.Shuffle
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.tv.material3.MaterialTheme
import androidx.tv.material3.Text
import au.com.sharpblue.veyra.tv.core.Album
import au.com.sharpblue.veyra.tv.core.AlbumListType
import au.com.sharpblue.veyra.tv.core.Artist
import au.com.sharpblue.veyra.tv.core.Collection
import au.com.sharpblue.veyra.tv.core.Format
import au.com.sharpblue.veyra.tv.core.MusicService
import au.com.sharpblue.veyra.tv.core.Playlist
import au.com.sharpblue.veyra.tv.core.SmartRule
import au.com.sharpblue.veyra.tv.core.Song
import au.com.sharpblue.veyra.tv.core.Storage
import au.com.sharpblue.veyra.tv.core.SyncItem
import au.com.sharpblue.veyra.tv.playback.PlaySource
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

private fun String.has(filter: String) = contains(filter, ignoreCase = true)
private fun dotted(vararg parts: String?) = parts.filter { !it.isNullOrEmpty() }.joinToString(" · ")

@Composable
private fun Filtered(title: String, content: @Composable (String) -> Unit) {
    var filter by rememberSaveable { mutableStateOf("") }
    Page(title, actions = { FilterButton(filter) { filter = it } }) { content(filter) }
}

@Composable
fun AlbumGrid(albums: List<Album>, subtitle: (Album) -> String? = { it.artist }, onEnd: (() -> Unit)? = null, onOpen: (Album) -> Unit) {
    LazyVerticalGrid(GridCells.Adaptive(140.dp), Modifier.fillMaxSize().focusGroup(), contentPadding = listPadding,
                     horizontalArrangement = Arrangement.spacedBy(10.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        itemsIndexed(albums, key = { _, a -> a.id }) { i, a ->
            if (onEnd != null && i >= albums.size - 12) LaunchedEffect(albums.size) { onEnd() }
            CoverCard(a.id, a.name, subtitle(a), a, first = i == 0, synced = a.synced != null) { onOpen(a) }
        }
    }
}

@Composable
private fun ArtistGrid(artists: List<Artist>, subtitle: (Artist) -> String?, onOpen: (Artist) -> Unit) {
    LazyVerticalGrid(GridCells.Adaptive(140.dp), Modifier.fillMaxSize().focusGroup(), contentPadding = listPadding,
                     horizontalArrangement = Arrangement.spacedBy(10.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        itemsIndexed(artists, key = { _, a -> a.id }) { i, a ->
            CoverCard(a.id, a.name, subtitle(a), a, first = i == 0, synced = a.synced != null) { onOpen(a) }
        }
    }
}

// On this TV

@Composable
fun LibraryScreen() {
    val graph = LocalGraph.current
    val nav = LocalNav.current
    val scope = rememberCoroutineScope()
    var storage by remember { mutableStateOf<Storage?>(null) }
    LaunchedEffect(graph.sync.revision) { storage = runCatching { graph.music.storage() }.getOrNull() }
    val s = storage
    Page("Library", s?.takeIf { it.songs > 0 }?.let {
        dotted(Format.songs(it.songs), Format.bytes(it.bytes), if (it.pending > 0) "${it.pending} still to download" else null)
    }) {
        PageList {
            item { IconLine("playlists", "Playlists", Icons.AutoMirrored.Default.QueueMusic, first = true) { nav.open(Screen.LibraryItems("playlist", "Playlists")) } }
            item { IconLine("smart", "Smart Lists", Icons.Default.AutoAwesome) { nav.open(Screen.LibraryItems("smart", "Smart Lists")) } }
            item { IconLine("artists", "Artists", Icons.Default.Mic) { nav.open(Screen.LibraryArtists) } }
            item { IconLine("albums", "Albums", Icons.Default.Album) { nav.open(Screen.LibraryAlbums) } }
            item { IconLine("songs", "Songs", Icons.Default.MusicNote) { nav.open(Screen.LibrarySongs) } }
            item {
                IconLine("all", "Shuffle Everything", Icons.Default.Shuffle, enabled = (s?.songs ?: 0) > 0) {
                    scope.launch {
                        runCatching { graph.music.librarySongs() }.onSuccess {
                            graph.player.play(it, PlaySource.Cycle(Collection.LIBRARY))
                            nav.show(Overlay.NowPlaying)
                        }
                    }
                }
            }
            if (s?.songs == 0) item {
                Note("Nothing is on this TV yet. That's fine: the Server tab plays straight from your server. To keep music here too, open an album, artist, playlist or smart list there and pick Sync to TV.")
            }
        }
    }
}

@Composable
fun LibraryItemsScreen(kind: String, title: String) {
    val graph = LocalGraph.current
    val nav = LocalNav.current
    Page(title) {
        Loaded(graph.sync.revision, load = { graph.music.libraryItems(kind) }) { items ->
            if (items.isEmpty()) Message("No ${title.lowercase()} on this TV. Sync some from the Server tab.")
            else PageList {
                itemsIndexed(items, key = { _, it -> it.id }) { i, item ->
                    Line("${item.id}", item.name,
                         if (item.downloaded < item.songCount) "${item.downloaded} of ${item.songCount} songs downloaded" else Format.songs(item.songCount),
                         first = i == 0, leading = { Cover(item, Modifier.size(44.dp)) }) { nav.open(Screen.LibraryItemSongs(item)) }
                }
            }
        }
    }
}

@Composable
private fun SongsPage(title: String, source: PlaySource, actions: @Composable () -> Unit = {}, load: suspend (MusicService) -> List<Song>) {
    val graph = LocalGraph.current
    Page(title, actions = actions) {
        Loaded(graph.sync.revision, load = { load(graph.music) }) { songs -> PageList { songs(songs, source) } }
    }
}

@Composable
fun LibraryItemSongsScreen(item: SyncItem) =
    SongsPage(item.name, if (item.kind == "album") PlaySource.Album else PlaySource.Cycle(Collection.of(item))) { it.libraryItemSongs(item.id) }

@Composable
fun LibraryArtistsScreen() {
    val graph = LocalGraph.current
    val nav = LocalNav.current
    Filtered("Artists") { filter ->
        Loaded(graph.sync.revision, load = { graph.music.libraryArtists() }) { all ->
            val shown = all.filter { it.name.has(filter) }
            if (shown.isEmpty()) Message(if (all.isEmpty()) "No artists on this TV." else "Nothing matches “$filter”.")
            else ArtistGrid(shown, { dotted("${it.albumCount ?: 0} albums", Format.songs(it.songCount ?: 0)) }) { nav.open(Screen.LibraryArtist(it)) }
        }
    }
}

@Composable
fun LibraryArtistScreen(artist: Artist) {
    val graph = LocalGraph.current
    val nav = LocalNav.current
    Page(artist.name) {
        Loaded(graph.sync.revision, load = { graph.music.libraryAlbums(artist.id) to graph.music.libraryArtistSongs(artist.id) }) { (albums, songs) ->
            PageList {
                songs(songs, PlaySource.Cycle(Collection.artist(artist.id)), heading = {
                    if (albums.isNotEmpty()) SectionTitle("Albums")
                    albums.forEach { a ->
                        Line("album ${a.id}", a.name, a.year?.toString(), leading = { Cover(a, Modifier.size(44.dp)) }) { nav.open(Screen.LibraryAlbum(a)) }
                    }
                    SectionTitle("Songs")
                })
            }
        }
    }
}

@Composable
fun LibraryAlbumsScreen() {
    val graph = LocalGraph.current
    val nav = LocalNav.current
    Filtered("Albums") { filter ->
        Loaded(graph.sync.revision, load = { graph.music.libraryAlbums() }) { all ->
            val shown = all.filter { it.name.has(filter) || it.artist.orEmpty().has(filter) }
            if (shown.isEmpty()) Message(if (all.isEmpty()) "No albums on this TV." else "Nothing matches “$filter”.")
            else AlbumGrid(shown) { nav.open(Screen.LibraryAlbum(it)) }
        }
    }
}

@Composable
private fun AlbumPage(album: Album, songs: List<Song>, actions: @Composable () -> Unit) {
    Row(Modifier.fillMaxSize().padding(start = 32.dp, end = 48.dp, top = 27.dp), Arrangement.spacedBy(28.dp)) {
        Column(Modifier.width(220.dp), Arrangement.spacedBy(8.dp)) {
            Cover(album, Modifier.size(220.dp))
            Text(album.name, style = MaterialTheme.typography.titleLarge, maxLines = 3, overflow = TextOverflow.Ellipsis)
            Text(dotted(album.artist, album.year?.toString()), color = dim)
            actions()
        }
        PageList { songs(songs, PlaySource.Album, numbered = true) }
    }
}

@Composable
fun LibraryAlbumScreen(album: Album) {
    val graph = LocalGraph.current
    Loaded(graph.sync.revision, load = { graph.music.libraryAlbumSongs(album.id) }) { AlbumPage(album, it) {} }
}

/** Unfiltered, it's the whole library's cycle; a search is shuffled once. */
@Composable
fun LibrarySongsScreen() {
    val graph = LocalGraph.current
    Filtered("Songs") { filter ->
        Loaded(graph.sync.revision, load = { graph.music.librarySongs() }) { all ->
            val shown = remember(all, filter) { all.filter { it.title.has(filter) || it.subtitle.has(filter) } }
            PageList { songs(shown, if (filter.isEmpty()) PlaySource.Cycle(Collection.LIBRARY) else PlaySource.Once) }
        }
    }
}

// On the server

@Composable
fun ServerScreen() {
    val nav = LocalNav.current
    Page("Server") {
        if (!LocalGraph.current.settings.server.isComplete) {
            return@Page Message("Add your AirSonic server in Settings to start.") {
                androidx.tv.material3.Button({ nav.pick(Tab.Settings) }, Modifier.remembersFocus("settings", first = true)) { Text("Open Settings") }
            }
        }
        PageList {
            item { IconLine("artists", "Artists", Icons.Default.Mic, first = true) { nav.open(Screen.ServerArtists) } }
            item { IconLine("albums", "Albums", Icons.Default.Album) { nav.open(Screen.ServerAlbums(AlbumListType.ByName)) } }
            item { IconLine("playlists", "Playlists", Icons.AutoMirrored.Default.QueueMusic) { nav.open(Screen.ServerPlaylists) } }
            item { IconLine("smart", "Smart Lists", Icons.Default.AutoAwesome) { nav.open(Screen.SmartLists) } }
            item { IconLine("genres", "Genres", Icons.Default.Category) { nav.open(Screen.Genres) } }
            item { SectionTitle("Albums") }
            listOf(AlbumListType.Newest, AlbumListType.Recent, AlbumListType.Frequent, AlbumListType.Starred, AlbumListType.Random).forEach { type ->
                item { Line(type.name, type.title) { nav.open(Screen.ServerAlbums(type)) } }
            }
        }
    }
}

@Composable
fun ServerArtistsScreen() {
    val graph = LocalGraph.current
    val nav = LocalNav.current
    Filtered("Artists") { filter ->
        Loaded(graph.sync.revision, load = { graph.music.artists() }) { all ->
            val shown = all.filter { it.name.has(filter) }
            if (shown.isEmpty()) Message("Nothing matches “$filter”.")
            else ArtistGrid(shown, { a -> a.albumCount?.let { "$it albums" } }) { nav.open(Screen.ServerArtist(it)) }
        }
    }
}

@Composable
fun ServerArtistScreen(artist: Artist) {
    val graph = LocalGraph.current
    val nav = LocalNav.current
    Page(artist.name, actions = { SyncButton("artist", artist.id, artist.name, coverArt = artist.coverArt, initially = artist.synced) }) {
        Loaded(graph.sync.revision, load = { graph.music.artist(artist.id) }) { detail ->
            AlbumGrid(detail.albums, { dotted(it.year?.toString(), it.songCount?.let(Format::songs)) }) { nav.open(Screen.ServerAlbum(it)) }
        }
    }
}

@Composable
fun ServerAlbumScreen(album: Album) {
    val graph = LocalGraph.current
    Loaded(graph.sync.revision, load = { graph.music.album(album.id) }) { detail ->
        AlbumPage(detail.album, detail.songs) { SyncButton("album", album.id, album.name, album.artist, album.coverArt, detail.album.synced) }
    }
}

/** The server's album lists come a page at a time. */
class AlbumPager(private val music: MusicService, private val type: AlbumListType, private val genre: String?) {
    val albums = mutableStateListOf<Album>()
    var error by mutableStateOf<String?>(null)
        private set
    var done by mutableStateOf(false)
        private set
    private var offset = 0
    private var loading = false

    suspend fun more() {
        if (loading || done) return
        loading = true
        try {
            val page = music.albumList(type, genre, offset, PAGE)
            offset += page.size
            val seen = albums.mapTo(HashSet()) { it.id }
            albums += page.filter { seen.add(it.id) }
            // "Random" never runs out.
            done = page.size < PAGE || type == AlbumListType.Random && albums.size >= 120
            error = null
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            error = e.message
        } finally {
            loading = false
        }
    }

    private companion object { const val PAGE = 60 }
}

@Composable
fun ServerAlbumsScreen(type: AlbumListType, genre: String?) {
    val graph = LocalGraph.current
    val nav = LocalNav.current
    val scope = rememberCoroutineScope()
    // Kept with the screen, so coming back doesn't start the list again.
    val pager = LocalEntry.current!!.keep { AlbumPager(graph.music, type, genre) }
    LaunchedEffect(pager) { pager.more() }
    Page(genre ?: if (type == AlbumListType.ByName) "Albums" else type.title) {
        when {
            pager.albums.isNotEmpty() -> AlbumGrid(pager.albums, onEnd = { scope.launch { pager.more() } }) { nav.open(Screen.ServerAlbum(it)) }
            pager.error != null -> Message(pager.error!!) {
                androidx.tv.material3.Button({ scope.launch { pager.more() } }, Modifier.remembersFocus("retry", first = true)) { Text("Try Again") }
            }
            pager.done -> Message("No albums here.")
            else -> Message("Loading…")
        }
    }
}

@Composable
fun ServerPlaylistsScreen() {
    val graph = LocalGraph.current
    val nav = LocalNav.current
    Page("Playlists") {
        Loaded(graph.sync.revision, load = { graph.music.playlists() }) { lists ->
            if (lists.isEmpty()) Message("Playlists made in AirSonic show up here.")
            else PageList {
                itemsIndexed(lists, key = { _, p -> p.id }) { i, p ->
                    Line(p.id, p.name, dotted(p.songCount?.let(Format::songs), Format.duration(p.duration)), first = i == 0,
                         leading = { Cover(p, Modifier.size(44.dp)) }, trailing = { SyncedMark(p.synced) }) { nav.open(Screen.ServerPlaylist(p)) }
                }
            }
        }
    }
}

@Composable
fun ServerPlaylistScreen(p: Playlist) = SongsPage(
    p.name, PlaySource.Cycle(Collection.playlist(p.id)),
    actions = { SyncButton("playlist", p.id, p.name, coverArt = p.coverArt, initially = p.synced) },
) { it.playlist(p.id).songs }

@Composable
fun GenresScreen() {
    val graph = LocalGraph.current
    val nav = LocalNav.current
    Filtered("Genres") { filter ->
        Loaded(load = { graph.music.genres() }) { all ->
            val shown = all.filter { it.value.has(filter) }
            PageList {
                item { Note("Hold OK on a genre to make a smart list of it.") }
                itemsIndexed(shown, key = { _, g -> g.value }) { i, g ->
                    Line(g.value, g.value, dotted("${g.albumCount ?: 0} albums", Format.songs(g.songCount ?: 0)), first = i == 0,
                         onLongClick = { nav.open(Screen.SmartEditor(null, g.value, SmartRule(genres = listOf(g.value)))) },
                    ) { nav.open(Screen.ServerAlbums(AlbumListType.ByName, g.value)) }
                }
            }
        }
    }
}

@Composable
fun SearchScreen() {
    val graph = LocalGraph.current
    val nav = LocalNav.current
    var query by rememberSaveable { mutableStateOf("") }
    Page("Search") {
        Column {
            TextLine("query", "Search the server", query, "Artists, albums, songs", first = true) { query = it.trim() }
            if (query.isNotEmpty()) Loaded(query, load = { delay(50); graph.music.search(query) }) { r ->
                if (r.isEmpty) Message("Nothing found for “$query”.")
                else PageList {
                    if (r.artists.isNotEmpty()) item { SectionTitle("Artists") }
                    itemsIndexed(r.artists, key = { _, a -> "ar ${a.id}" }) { _, a ->
                        Line("ar ${a.id}", a.name, leading = { Cover(a, Modifier.size(44.dp)) }, trailing = { SyncedMark(a.synced) }) { nav.open(Screen.ServerArtist(a)) }
                    }
                    if (r.albums.isNotEmpty()) item { SectionTitle("Albums") }
                    itemsIndexed(r.albums, key = { _, a -> "al ${a.id}" }) { _, a ->
                        Line("al ${a.id}", a.name, a.artist, leading = { Cover(a, Modifier.size(44.dp)) }, trailing = { SyncedMark(a.synced) }) { nav.open(Screen.ServerAlbum(a)) }
                    }
                    if (r.songs.isNotEmpty()) {
                        item { SectionTitle("Songs") }
                        songs(r.songs, PlaySource.Once)
                    }
                }
            }
        }
    }
}

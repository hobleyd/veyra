package au.com.sharpblue.veyra.tv.ui

import android.os.Build
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.AutoAwesome
import androidx.compose.material.icons.filled.Delete
import androidx.compose.material.icons.filled.Lock
import androidx.compose.material.icons.filled.MusicNote
import androidx.compose.material.icons.filled.NetworkCheck
import androidx.compose.material.icons.filled.PhotoLibrary
import androidx.compose.material.icons.filled.Stop
import androidx.compose.material.icons.filled.Sync
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.tv.material3.MaterialTheme
import androidx.tv.material3.Text
import au.com.sharpblue.veyra.tv.BuildConfig
import au.com.sharpblue.veyra.tv.core.DamagedSong
import au.com.sharpblue.veyra.tv.core.Effect
import au.com.sharpblue.veyra.tv.core.EngineException
import au.com.sharpblue.veyra.tv.core.Format
import au.com.sharpblue.veyra.tv.core.JellyfinAlbum
import au.com.sharpblue.veyra.tv.core.JellyfinCode
import au.com.sharpblue.veyra.tv.core.PhotoMatch
import au.com.sharpblue.veyra.tv.core.PhotoPlace
import au.com.sharpblue.veyra.tv.core.Settings
import au.com.sharpblue.veyra.tv.core.Storage
import au.com.sharpblue.veyra.tv.core.SyncItem
import au.com.sharpblue.veyra.tv.core.tidyAddress
import au.com.sharpblue.veyra.tv.slideshow.Immich
import au.com.sharpblue.veyra.tv.slideshow.ImmichAlbum
import au.com.sharpblue.veyra.tv.slideshow.PhotoSource
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

@Composable
fun SyncScreen() {
    val graph = LocalGraph.current
    val sync = graph.sync
    val scope = rememberCoroutineScope()
    var items by remember { mutableStateOf<List<SyncItem>>(emptyList()) }
    var storage by remember { mutableStateOf<Storage?>(null) }
    var damaged by remember { mutableStateOf<List<DamagedSong>>(emptyList()) }
    var removing by remember { mutableStateOf<SyncItem?>(null) }
    var removingAll by remember { mutableStateOf(false) }
    LaunchedEffect(sync.revision) {
        runCatching { graph.music.syncItems() }.onSuccess { items = it }
        storage = runCatching { graph.music.storage() }.getOrNull()
        damaged = runCatching { graph.music.damagedSongs() }.getOrDefault(emptyList())
    }
    val s = sync.status
    Page("Sync", storage?.let { "${Format.songs(it.songs)} on this TV · ${Format.bytes(it.bytes)}" }) {
        PageList {
            item {
                Column(Modifier.padding(16.dp).width(520.dp), Arrangement.spacedBy(6.dp)) {
                    if (s.running) {
                        Text(s.phaseTitle, style = MaterialTheme.typography.titleMedium)
                        Text(s.current ?: "", color = dim, maxLines = 1)
                        Bar(s.fraction)
                        if (s.bytesTotal > 0) Text("${Format.bytes(s.bytesDone)} of about ${Format.bytes(s.bytesTotal)}", color = dim, style = MaterialTheme.typography.bodySmall)
                    } else {
                        Text(s.result ?: "Not synced yet", style = MaterialTheme.typography.titleMedium)
                        s.finishedAt?.let { Text(Format.ago(it), color = dim) }
                    }
                    sync.lastError?.let { Text(it, color = MaterialTheme.colorScheme.error) }
                }
            }
            item {
                if (s.running) IconLine("sync", "Stop Syncing", Icons.Default.Stop, first = true) { sync.cancel() }
                else IconLine("sync", "Sync Now", Icons.Default.Sync, first = true) { sync.start() }
            }
            if (s.errors.isNotEmpty()) {
                item { SectionTitle("Problems last time") }
                itemsIndexed(s.errors) { _, e -> Note(e) }
            }
            item { SectionTitle("Syncing to this TV") }
            if (items.isEmpty()) item { Note("Nothing is set to sync. Open an album, artist, playlist or smart list on the Server tab and pick Sync to TV.") }
            itemsIndexed(items, key = { _, it -> it.id }) { _, item ->
                Line("${item.id}", item.name, item.detail, subtitleColor = if (item.error != null) MaterialTheme.colorScheme.error else dim,
                     leading = { Cover(item, Modifier.size(44.dp), if (item.kind == "smart") Icons.Default.AutoAwesome else Icons.Default.MusicNote) }) { removing = item }
            }
            if (damaged.isNotEmpty()) {
                item { SectionTitle("Damaged files") }
                itemsIndexed(damaged, key = { _, d -> "d ${d.song.id}" }) { _, d ->
                    Line("d ${d.song.id}", d.song.title, listOfNotNull(d.song.artist, d.damage).joinToString(" · "), subtitleColor = Color(0xFFFFB870)) {}
                }
                item { Note("These files are damaged on your server, so they stop or skip part way through. Once a day, sync downloads each again and keeps the new copy if it plays further.") }
            }
            item { SectionTitle("Options") }
            item { SwitchLine("auto", "Sync when Veyra opens", graph.settings.autoSync) { graph.settings.autoSync = it } }
            item { IconLine("removeAll", "Remove All Downloads", Icons.Default.Delete, enabled = items.isNotEmpty() && !s.running) { removingAll = true } }
        }
    }
    removing?.let { item ->
        Menu(item.name, { removing = null }, listOf(
            MenuItem("Keep It") {},
            MenuItem("Stop Syncing") { scope.launch { runCatching { sync.remove(item.id) } } },
        ), note = "Its songs are deleted from this TV, unless something else that syncs includes them.")
    }
    if (removingAll) Menu("Remove everything from this TV?", { removingAll = false }, listOf(
        MenuItem("Keep It") {},
        MenuItem("Remove All Downloads") { scope.launch { runCatching { graph.music.removeAllDownloads() }; sync.changed() } },
    ), note = "Nothing will be set to sync, and every downloaded song is deleted. Your server isn't touched.")
}

@Composable
fun SettingsScreen() {
    val graph = LocalGraph.current
    val nav = LocalNav.current
    val scope = rememberCoroutineScope()
    var draft by remember { mutableStateOf(graph.settings.server) }
    var said by remember { mutableStateOf<Pair<Boolean, String>?>(null) }
    var bitrate by remember { mutableIntStateOf(0) }
    LaunchedEffect(Unit) { runCatching { graph.music.settings() }.onSuccess { bitrate = it.maxBitrate } }
    Page("Settings") {
        PageList {
            item { SectionTitle("AirSonic server") }
            item { TextLine("url", "Server address", draft.url, "e.g. airsonic.example.com", address = true, first = true) { draft = draft.copy(url = it) } }
            item { TextLine("user", "Username", draft.username) { draft = draft.copy(username = it) } }
            item { TextLine("password", "Password", draft.password, secret = true) { draft = draft.copy(password = it) } }
            item {
                IconLine("test", if (draft != graph.settings.server) "Save and Test" else "Test Connection", Icons.Default.NetworkCheck, enabled = draft.isComplete) {
                    draft = draft.tidied()
                    graph.settings.saveServer(draft)
                    graph.configure(draft)
                    said = null
                    scope.launch {
                        said = runCatching { graph.music.ping() }.fold({ true to "Connected (Subsonic API ${it.version})" }, { false to (it.message ?: "It didn't work.") })
                        graph.sync.changed()
                    }
                }
            }
            said?.let { (ok, text) -> item { Text(text, Modifier.padding(horizontal = 16.dp), color = if (ok) Color(0xFF8FE3A5) else MaterialTheme.colorScheme.error) } }
            item { Note("The password is kept encrypted on this TV and never sent: Veyra signs in with a token made from it.") }

            item { SectionTitle("Playback") }
            item { SwitchLine("level", "Same Loudness for Every Song", graph.player.levelling) { graph.player.changeLevelling(it) } }
            item { Note("For synced songs, which are measured once. Streamed songs play at their own level.") }
            item { IconLine("show", "Photo Slideshow", Icons.Default.PhotoLibrary, "Pictures that move to the music") { nav.open(Screen.SlideshowSettings) } }

            item { SectionTitle("Downloads and streaming") }
            item {
                ChoiceLine("rate", "Quality", bitrate, listOf(0, 320, 256, 192, 128), { if (it == 0) "Original" else "$it kbps" }) {
                    bitrate = it
                    scope.launch { runCatching { graph.music.setMaxBitrate(it) } }
                }
            }
            item { Note("Original keeps the files as they are on the server. Anything else asks AirSonic for MP3. Formats this TV can't play (Apple Lossless, WMA…) are always converted.") }
            item { SectionTitle("About") }
            item { Note("Veyra ${BuildConfig.VERSION_NAME} (${BuildConfig.VERSION_CODE})") }
        }
    }
}

@Composable
fun SlideshowSettingsScreen() {
    val settings = LocalGraph.current.settings
    val context = LocalContext.current
    var allowed by remember { mutableStateOf(PhotoSource.allowed(context)) }
    val ask = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { allowed = it }
    Page("Photo Slideshow") {
        PageList {
            item { SwitchLine("open", "Open When Music Plays", settings.opensWithMusic, first = true) { settings.opensWithMusic = it } }
            item { SectionTitle("Pictures") }
            item {
                ChoiceLine("place", "Show", settings.photoPlace, PhotoPlace.entries, { it.title }) {
                    settings.photoPlace = it
                    if (it == PhotoPlace.Device && !allowed) ask.launch(PhotoSource.permission)
                }
            }
            if (settings.photoPlace == PhotoPlace.Device && !allowed) item { Note("Veyra isn't allowed to see this TV's photos, so album covers show instead. Allow it in the TV's own Settings → Apps → Veyra.") }
            if (settings.photoPlace == PhotoPlace.Jellyfin) item { Jellyfin(settings) }
            if (settings.photoPlace == PhotoPlace.Immich) immich(settings)
            if (settings.photoPlace != PhotoPlace.Covers) {
                item { ChoiceLine("match", "Match the song", settings.photoMatch, PhotoMatch.entries, { it.title }) { settings.photoMatch = it } }
                item {
                    Note(when (settings.photoMatch) {
                        PhotoMatch.Off -> "Photos come at random."
                        PhotoMatch.Words -> if (settings.photoPlace == PhotoPlace.Immich)
                            "Immich's smart search finds photos like the song's title and the things its lyrics mention, such as the sea or a church. They take turns with random ones."
                        else "Only Immich can search photos by what's in them, so these come at random. Choose Immich server above, or The song's year."
                        PhotoMatch.Year -> "Photos taken the year the song came out, or random ones if there are none from then."
                    })
                }
            }
            item { ChoiceLine("seconds", "Change picture", settings.secondsPerPhoto, Settings.photoLengths, { "Every $it seconds" }) { settings.secondsPerPhoto = it } }
            item { SectionTitle("Effects") }
            item { ChoiceLine("effect", "Effect", settings.effect, Effect.entries, { it.title }) { settings.effect = it } }
            item { StepButtons("strength", "Strength", "${settings.strength} of 10") { settings.strength = (settings.strength + it).coerceIn(0, 10) } }
            item { Note("The effects pulse and shift colour with the music. Turn the strength down if you're sensitive to that.") }
            item { SectionTitle("Lyrics") }
            item { SwitchLine("lyrics", "Show Lyrics", settings.showsLyrics) { settings.showsLyrics = it } }
            item { Note("Each song is looked up once on LRCLIB, a free public lyrics database, which is sent its title, artist, album and length.") }
        }
    }
}

/** Signing in to Jellyfin by a code, so that no password is ever on the TV. */
@Composable
private fun Jellyfin(settings: Settings) {
    val music = LocalGraph.current.music
    val scope = rememberCoroutineScope()
    val context = LocalContext.current
    var said by remember { mutableStateOf<String?>(null) }
    var code by remember { mutableStateOf<JellyfinCode?>(null) }
    var busy by remember { mutableStateOf(false) }
    var albums by remember { mutableStateOf<List<JellyfinAlbum>>(emptyList()) }
    val login = settings.jellyfin
    LaunchedEffect(login) {
        albums = emptyList()
        if (login == null) return@LaunchedEffect
        runCatching { music.jellyfinAlbums(login) }.onSuccess { albums = it; said = null }.onFailure {
            if (it is CancellationException) throw it
            said = it.message
            if ((it as? EngineException)?.code == 401) settings.saveJellyfin(null)
        }
    }
    fun signIn() {
        if (busy || settings.jellyfinUrl.isEmpty()) return
        busy = true
        said = "Connecting…"
        scope.launch {
            val name = android.provider.Settings.Global.getString(context.contentResolver, "device_name") ?: Build.MODEL ?: "TV"
            runCatching { music.jellyfinStart(settings.jellyfinUrl, name) }.onSuccess { code = it; said = null }.onFailure { said = it.message }
            busy = false
        }
    }
    fun signOut(login: JsonObject) {
        settings.saveJellyfin(null)
        scope.launch {
            said = runCatching { music.jellyfinSignOut(login) }.fold({ "Signed out." },
                { "Signed out on this TV, but Jellyfin couldn't be told. Remove this TV there too, under Dashboard → Devices." })
        }
    }
    Column {
        if (login == null) TextLine("jellyfinUrl", "Jellyfin address", settings.jellyfinUrl, "e.g. https://jellyfin.example.com", address = true) {
            settings.saveJellyfinUrl(tidyAddress(it))
            said = null
        } else ChoiceLine("jellyfinAlbum", "Album", settings.jellyfinAlbum, listOf(null) + albums.map { it.id },
                          { id -> if (id == null) "All photos" else albums.firstOrNull { it.id == id }?.name ?: "Chosen album" }) { settings.saveJellyfinAlbum(it) }
        // One button for both, so that it keeps the focus as it changes.
        IconLine("jellyfinSign", if (login == null) "Sign In" else "Sign Out of Jellyfin", Icons.Default.Lock,
                 if (login == null) "Shows a code to approve on your phone or computer" else "Signed in as ${(login["user"] as? JsonPrimitive)?.content}") {
            if (login == null) signIn() else signOut(login)
        }
        said?.let { Note(it) }
        Note(if (login == null) "Use a Jellyfin user made for the TV, which isn't an administrator and can only see your photos. Veyra never sees its password, and only connects over https."
             else "The login is kept encrypted on this TV. If you lose the TV, remove it in Jellyfin under Dashboard → Devices and the login stops working.")
    }
    code?.let { waiting ->
        LaunchedEffect(waiting) {
            while (code == waiting) {
                delay(2_000)
                // Seen through even if this closes meanwhile, or a login
                // could be given out that nobody has.
                withContext(NonCancellable) {
                    runCatching { music.jellyfinCheck(waiting) }.onSuccess { if (it != null) { settings.saveJellyfin(it); code = null } }
                        .onFailure { said = it.message; code = null }
                }
            }
        }
        Menu("Code: ${waiting.code}", { code = null }, listOf(MenuItem("Cancel") {}),
             note = "On your phone or computer, sign in to Jellyfin as the user for this TV, open Settings → Quick Connect and enter this code.")
    }
}

private fun androidx.compose.foundation.lazy.LazyListScope.immich(settings: Settings) {
    item {
        val scope = rememberCoroutineScope()
        var url by remember { mutableStateOf(settings.immichUrl) }
        var key by remember { mutableStateOf(settings.immichKey) }
        var albums by remember { mutableStateOf<List<ImmichAlbum>>(emptyList()) }
        var said by remember { mutableStateOf<String?>(null) }
        fun load() = scope.launch {
            if (settings.immichUrl.isEmpty() || settings.immichKey.isEmpty()) return@launch
            said = "Connecting…"
            said = runCatching { Immich(settings.immichUrl, settings.immichKey).albums() }
                .fold({ albums = it; "Connected" }, { it.message ?: "Couldn't reach Immich." })
        }
        LaunchedEffect(Unit) { load() }
        Column {
            TextLine("immichUrl", "Immich address", url, "e.g. https://immich.example.com", address = true) {
                url = tidyAddress(it)
                settings.saveImmich(url, key)
                load()
            }
            TextLine("immichKey", "API key", key, secret = true) {
                key = it.trim()
                settings.saveImmich(url, key)
                load()
            }
            ChoiceLine("immichAlbum", "Album", settings.immichAlbum, listOf(null) + albums.map { it.id },
                       { id -> if (id == null) "All photos" else albums.firstOrNull { it.id == id }?.albumName ?: "Chosen album" }) { settings.saveImmichAlbum(it) }
            Note((said?.let { "${it.trimEnd('.')}. " } ?: "") + "Veyra only connects over https. Make a key in Immich under Account Settings → API Keys, with asset.read, asset.view and album.read.")
        }
    }
}

package au.com.sharpblue.veyra.tv.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.focusGroup
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.CloudDownload
import androidx.compose.material.icons.filled.DownloadDone
import androidx.compose.material.icons.filled.MusicNote
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.Shuffle
import androidx.compose.material.icons.filled.Sync
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.tv.material3.Button
import androidx.tv.material3.ClickableSurfaceDefaults
import androidx.tv.material3.ColorScheme
import androidx.tv.material3.Icon
import androidx.tv.material3.ListItem
import androidx.tv.material3.ListItemDefaults
import androidx.tv.material3.LocalContentColor
import androidx.tv.material3.MaterialTheme
import androidx.tv.material3.OutlinedButton
import androidx.tv.material3.Surface
import androidx.tv.material3.SurfaceDefaults
import androidx.tv.material3.Switch
import androidx.tv.material3.Text
import androidx.tv.material3.darkColorScheme
import au.com.sharpblue.veyra.tv.core.Covered
import au.com.sharpblue.veyra.tv.core.Format
import au.com.sharpblue.veyra.tv.core.ItemProgress
import au.com.sharpblue.veyra.tv.core.Song
import au.com.sharpblue.veyra.tv.playback.PlaySource
import coil3.compose.AsyncImage
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import java.io.File

val veyraColors: ColorScheme = darkColorScheme(
    primary = Color(0xFFC285EB), onPrimary = Color(0xFF2A0E3D),
    primaryContainer = Color(0xFF4B2A66), onPrimaryContainer = Color(0xFFF1DBFF),
    secondaryContainer = Color(0xFF2B2338), onSecondaryContainer = Color(0xFFE9DFF5),
    surface = Color(0xFF0E0B14), onSurface = Color(0xFFEDE8F4),
    surfaceVariant = Color(0xFF1D1827), onSurfaceVariant = Color(0xFFB0A7BE),
    background = Color(0xFF0E0B14), onBackground = Color(0xFFEDE8F4),
    border = Color(0xFF5B5069), error = Color(0xFFFFA39A),
)

val dim @Composable get() = MaterialTheme.colorScheme.onSurfaceVariant

@Composable
fun Cover(of: Covered?, modifier: Modifier = Modifier, icon: ImageVector = Icons.Default.MusicNote) =
    Cover(of?.coverPath, of?.coverUrl, modifier, icon)

@Composable
fun Cover(path: String?, url: String?, modifier: Modifier = Modifier, icon: ImageVector = Icons.Default.MusicNote) {
    Box(modifier.clip(RoundedCornerShape(8.dp)).background(MaterialTheme.colorScheme.secondaryContainer), Alignment.Center) {
        Icon(icon, null, Modifier.fillMaxSize(0.4f), tint = MaterialTheme.colorScheme.primary.copy(alpha = 0.6f))
        val model: Any? = path?.let(::File) ?: url
        if (model != null) AsyncImage(model, null, Modifier.fillMaxSize(), contentScale = ContentScale.Crop)
    }
}

/** A screen's title, its buttons beside it, and what's below. */
@Composable
fun Page(title: String, note: String? = null, actions: @Composable () -> Unit = {}, content: @Composable () -> Unit) {
    Column(Modifier.fillMaxSize().padding(start = 32.dp, end = 48.dp, top = 27.dp)) {
        Row(Modifier.fillMaxWidth().padding(bottom = 14.dp), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) {
                Text(title, style = MaterialTheme.typography.headlineMedium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                if (note != null) Text(note, color = dim, style = MaterialTheme.typography.bodyMedium, maxLines = 1)
            }
            actions()
        }
        content()
    }
}

val listPadding = PaddingValues(top = 4.dp, bottom = 40.dp)

@Composable
fun PageList(content: LazyListScope.() -> Unit) {
    LazyColumn(Modifier.fillMaxSize().focusGroup(), contentPadding = listPadding, verticalArrangement = Arrangement.spacedBy(4.dp), content = content)
}

/** Loads something and shows it, or says what went wrong. */
@Composable
fun <T> Loaded(vararg keys: Any?, load: suspend () -> T, content: @Composable (T) -> Unit) {
    var value by remember { mutableStateOf<Result<T>?>(null) }
    var tries by remember { mutableIntStateOf(0) }
    LaunchedEffect(tries, *keys) {
        val got = try { Result.success(load()) } catch (e: CancellationException) { throw e } catch (e: Exception) { Result.failure(e) }
        // What's showing stays if only reloading it failed.
        if (got.isSuccess || value?.isSuccess != true) value = got
    }
    val now = value
    val entry = LocalEntry.current
    if (now == null && entry != null) DisposableEffect(entry) {
        entry.loading++
        onDispose { entry.loading-- }
    }
    when {
        now == null -> Message("Loading…")
        now.isFailure -> Message(now.exceptionOrNull()?.message ?: "Something went wrong.") {
            Button({ value = null; tries++ }, Modifier.remembersFocus("retry", first = true)) { Text("Try Again") }
        }
        else -> content(now.getOrThrow())
    }
}

@Composable
fun Message(text: String, action: (@Composable () -> Unit)? = null) {
    Column(Modifier.fillMaxSize(), Arrangement.spacedBy(20.dp, Alignment.CenterVertically), Alignment.CenterHorizontally) {
        Text(text, Modifier.widthIn(max = 520.dp), color = dim, style = MaterialTheme.typography.titleMedium,
             textAlign = androidx.compose.ui.text.style.TextAlign.Center)
        action?.invoke()
    }
}

@Composable
fun Line(
    key: String, title: String, subtitle: String? = null, first: Boolean = false, enabled: Boolean = true,
    subtitleColor: Color = dim, leading: (@Composable () -> Unit)? = null, trailing: (@Composable () -> Unit)? = null,
    onLongClick: (() -> Unit)? = null, modifier: Modifier = Modifier, onClick: () -> Unit,
) {
    ListItem(
        selected = false, onClick = onClick, onLongClick = onLongClick, enabled = enabled,
        modifier = modifier.fillMaxWidth().remembersFocus(key, first),
        scale = ListItemDefaults.scale(focusedScale = 1.01f),
        colors = ListItemDefaults.colors(
            focusedContainerColor = MaterialTheme.colorScheme.primaryContainer,
            focusedContentColor = MaterialTheme.colorScheme.onPrimaryContainer,
        ),
        headlineContent = { Text(title, maxLines = 1, overflow = TextOverflow.Ellipsis) },
        supportingContent = subtitle?.takeIf { it.isNotEmpty() }?.let { { Text(it, color = subtitleColor, maxLines = 2, overflow = TextOverflow.Ellipsis) } },
        leadingContent = leading?.let { { it() } },
        trailingContent = trailing,
    )
}

@Composable
fun IconLine(key: String, title: String, icon: ImageVector, subtitle: String? = null, first: Boolean = false, enabled: Boolean = true, onClick: () -> Unit) =
    Line(key, title, subtitle, first, enabled, leading = { Icon(icon, null, Modifier.size(24.dp), tint = MaterialTheme.colorScheme.primary) }, onClick = onClick)

@Composable
fun SwitchLine(key: String, title: String, on: Boolean, subtitle: String? = null, first: Boolean = false, onChange: (Boolean) -> Unit) =
    Line(key, title, subtitle, first, trailing = { Switch(on, null) }) { onChange(!on) }

/** A setting with a few values; OK moves to the next, or opens the list. */
@Composable
fun <T> ChoiceLine(key: String, title: String, value: T, options: List<T>, name: (T) -> String, subtitle: String? = null, onPick: (T) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Line(key, title, subtitle, trailing = { Text(name(value), color = MaterialTheme.colorScheme.primary) }) { open = true }
    if (open) Menu(title, { open = false }, options.map { o -> MenuItem(name(o), checked = o == value) { onPick(o) } })
}

/** A number changed with left and right. */
@Composable
fun StepButtons(key: String, title: String, value: String, onChange: (Int) -> Unit) {
    Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
        Text(title, Modifier.weight(1f))
        OutlinedButton({ onChange(-1) }, Modifier.remembersFocus("$key-")) { Text("−") }
        Text(value, Modifier.width(110.dp), textAlign = androidx.compose.ui.text.style.TextAlign.Center)
        OutlinedButton({ onChange(1) }, Modifier.remembersFocus("$key+")) { Text("+") }
    }
}

@Composable
fun SectionTitle(text: String) {
    Text(text, Modifier.padding(start = 16.dp, top = 18.dp, bottom = 4.dp), color = MaterialTheme.colorScheme.primary,
         style = MaterialTheme.typography.titleSmall)
}

@Composable
fun Note(text: String) {
    Text(text, Modifier.padding(horizontal = 16.dp, vertical = 6.dp).widthIn(max = 620.dp), color = dim, style = MaterialTheme.typography.bodySmall)
}

/** A cover with a name under it, for grids. */
@Composable
fun CoverCard(key: String, title: String, subtitle: String?, of: Covered, first: Boolean, synced: Boolean = false, onClick: () -> Unit) {
    Surface(
        onClick, Modifier.fillMaxWidth().remembersFocus(key, first),
        shape = ClickableSurfaceDefaults.shape(RoundedCornerShape(12.dp)),
        scale = ClickableSurfaceDefaults.scale(focusedScale = 1.05f),
        colors = ClickableSurfaceDefaults.colors(
            containerColor = Color.Transparent, focusedContainerColor = MaterialTheme.colorScheme.primaryContainer,
            focusedContentColor = MaterialTheme.colorScheme.onPrimaryContainer, pressedContainerColor = MaterialTheme.colorScheme.primaryContainer,
        ),
    ) {
        Column(Modifier.padding(8.dp)) {
            Box {
                Cover(of, Modifier.fillMaxWidth().aspectRatio(1f))
                if (synced) Icon(Icons.Default.DownloadDone, "Synced", Modifier.align(Alignment.TopEnd).padding(6.dp)
                    .background(Color(0xCC0E0B14), RoundedCornerShape(50)).padding(4.dp).size(16.dp), tint = MaterialTheme.colorScheme.primary)
            }
            Text(title, Modifier.padding(top = 6.dp), maxLines = 1, overflow = TextOverflow.Ellipsis, style = MaterialTheme.typography.titleSmall)
            Text(subtitle ?: "", maxLines = 1, overflow = TextOverflow.Ellipsis, color = dim, style = MaterialTheme.typography.bodySmall)
        }
    }
}

@Composable
fun SyncedMark(synced: Int?) {
    if (synced != null) Icon(Icons.Default.DownloadDone, "Synced", Modifier.size(20.dp), tint = MaterialTheme.colorScheme.primary)
}

/** Sync this to the TV, or stop. */
@Composable
fun SyncButton(kind: String, ref: String, name: String, subtitle: String? = null, coverArt: String? = null, initially: Int?) {
    val graph = LocalGraph.current
    val scope = rememberCoroutineScope()
    var id by remember(ref) { mutableStateOf(initially) }
    LaunchedEffect(graph.sync.revision) {
        runCatching { graph.music.syncItems(kind) }.onSuccess { list -> id = list.firstOrNull { it.ref == ref }?.id }
    }
    val progress = id?.let { graph.sync.progress(it) }
    OutlinedButton({
        scope.launch {
            val now = id
            runCatching {
                id = if (now == null) graph.sync.add(kind, ref, name, subtitle, coverArt) else { graph.sync.remove(now); null }
            }
        }
    }, Modifier.remembersFocus("sync")) {
        Icon(if (id == null) Icons.Default.CloudDownload else if (progress != null) Icons.Default.Sync else Icons.Default.CheckCircle, null, Modifier.size(18.dp))
        Spacer(Modifier.width(8.dp))
        Text(when (progress) {
            null -> if (id == null) "Sync to TV" else "Synced"
            ItemProgress.Counting -> "Waiting…"
            is ItemProgress.Downloading -> "${(progress.fraction * 100).toInt()}%"
        })
    }
}

/** Play and Shuffle, then the songs. Hold OK on a song for more. */
fun LazyListScope.songs(songs: List<Song>, source: PlaySource, numbered: Boolean = false, heading: (@Composable () -> Unit)? = null) {
    item(key = "play") {
        val player = LocalGraph.current.player
        val nav = LocalNav.current
        Row(Modifier.padding(bottom = 8.dp), Arrangement.spacedBy(12.dp)) {
            val cycles = source is PlaySource.Cycle
            Button({ player.play(songs, source); nav.show(Overlay.NowPlaying) }, Modifier.remembersFocus("play", first = true), enabled = songs.isNotEmpty()) {
                Icon(if (cycles) Icons.Default.Shuffle else Icons.Default.PlayArrow, null, Modifier.size(18.dp))
                Spacer(Modifier.width(8.dp))
                Text(if (cycles || source == PlaySource.Once) "Shuffle" else "Play")
            }
            if (!cycles && source != PlaySource.Once) OutlinedButton({ player.play(songs, PlaySource.Once); nav.show(Overlay.NowPlaying) }, Modifier.remembersFocus("shuffle"), enabled = songs.isNotEmpty()) {
                Icon(Icons.Default.Shuffle, null, Modifier.size(18.dp))
                Spacer(Modifier.width(8.dp))
                Text("Shuffle")
            }
        }
    }
    if (heading != null) item(key = "heading") { Column { heading() } }
    itemsIndexed(songs, key = { i, s -> "$i ${s.id}" }) { i, song -> SongLine(songs, i, source, if (numbered) song.track ?: (i + 1) else null) }
}

@Composable
private fun SongLine(songs: List<Song>, i: Int, source: PlaySource, number: Int?) {
    val song = songs[i]
    val player = LocalGraph.current.player
    val nav = LocalNav.current
    var menu by remember { mutableStateOf(false) }
    val playing = player.current?.id == song.id
    Line(
        "$i ${song.id}", song.title, if (number == null) song.subtitle else song.artist,
        leading = {
            if (number != null) Text("$number", Modifier.width(28.dp), color = if (playing) MaterialTheme.colorScheme.primary else dim)
            else Cover(song.coverPath, song.coverUrl, Modifier.size(40.dp))
        },
        trailing = {
            Row(horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
                if (playing) Icon(Icons.Default.PlayArrow, "Playing", Modifier.size(20.dp), tint = MaterialTheme.colorScheme.primary)
                if (song.isDownloaded) Icon(Icons.Default.DownloadDone, "On this TV", Modifier.size(18.dp), tint = dim)
                Text(Format.duration(song.duration), color = dim)
            }
        },
        onLongClick = { menu = true },
    ) { player.play(songs, source, i); nav.show(Overlay.NowPlaying) }
    if (menu) Menu(song.title, { menu = false }, listOf(
        MenuItem("Play Now") { player.play(songs, source, i); nav.show(Overlay.NowPlaying) },
        MenuItem("Play Next") { player.playNext(song) },
        MenuItem("Add to Queue") { player.playLast(listOf(song)) },
    ))
}

class MenuItem(val title: String, val checked: Boolean = false, val act: () -> Unit)

@Composable
fun Menu(title: String, onClose: () -> Unit, items: List<MenuItem>, note: String? = null) {
    Dialog(onClose) {
        val first = remember { FocusRequester() }
        Surface(Modifier.width(380.dp), shape = RoundedCornerShape(16.dp), colors = SurfaceDefaults.colors(MaterialTheme.colorScheme.surfaceVariant)) {
            Column(Modifier.padding(16.dp)) {
                Text(title, Modifier.padding(start = 12.dp, bottom = 8.dp), style = MaterialTheme.typography.titleMedium, maxLines = 2, overflow = TextOverflow.Ellipsis)
                if (note != null) Text(note, Modifier.padding(start = 12.dp, bottom = 8.dp), color = dim, style = MaterialTheme.typography.bodySmall)
                val start = items.indexOfFirst { it.checked }.coerceAtLeast(0)
                LazyColumn {
                    itemsIndexed(items) { i, item ->
                        ListItem(
                            selected = false, onClick = { onClose(); item.act() },
                            modifier = if (i == start) Modifier.focusRequester(first) else Modifier,
                            headlineContent = { Text(item.title) },
                            trailingContent = { if (item.checked) Icon(Icons.Default.CheckCircle, "Chosen", Modifier.size(20.dp)) },
                            colors = ListItemDefaults.colors(focusedContainerColor = MaterialTheme.colorScheme.primaryContainer,
                                                             focusedContentColor = MaterialTheme.colorScheme.onPrimaryContainer),
                        )
                    }
                }
                LaunchedEffect(Unit) { runCatching { first.requestFocus() } }
            }
        }
    }
}

/** Text that's typed in a dialog, so the keyboard doesn't open by passing over it. */
@Composable
fun TextLine(key: String, title: String, value: String, placeholder: String = "Not set", secret: Boolean = false, address: Boolean = false, first: Boolean = false, onChange: (String) -> Unit) {
    var open by remember { mutableStateOf(false) }
    val shown = if (value.isEmpty()) placeholder else if (secret) "•".repeat(value.length.coerceAtMost(12)) else value
    Line(key, title, shown, first) { open = true }
    if (open) TextDialog(title, value, secret, address, { open = false }) { onChange(it); open = false }
}

@Composable
fun FilterButton(text: String, onChange: (String) -> Unit) {
    var open by remember { mutableStateOf(false) }
    OutlinedButton({ open = true }, Modifier.remembersFocus("filter")) {
        Icon(Icons.Default.Search, null, Modifier.size(18.dp))
        Spacer(Modifier.width(8.dp))
        Text(if (text.isEmpty()) "Filter" else "“$text”", maxLines = 1)
    }
    if (open) TextDialog("Filter", text, false, false, { open = false }) { onChange(it.trim()); open = false }
}

@Composable
fun TextDialog(title: String, value: String, secret: Boolean, address: Boolean, onClose: () -> Unit, onDone: (String) -> Unit) {
    Dialog(onClose, DialogProperties(usePlatformDefaultWidth = false)) {
        var text by remember { mutableStateOf(TextFieldValue(value, TextRange(value.length))) }
        val field = remember { FocusRequester() }
        val done = remember { FocusRequester() }
        // At the top, out of the keyboard's way.
        Box(Modifier.fillMaxSize().padding(top = 40.dp), Alignment.TopCenter) {
            Surface(Modifier.width(560.dp), shape = RoundedCornerShape(16.dp), colors = SurfaceDefaults.colors(MaterialTheme.colorScheme.surfaceVariant)) {
                Column(Modifier.padding(20.dp), Arrangement.spacedBy(14.dp)) {
                    Text(title, style = MaterialTheme.typography.titleMedium)
                    BasicTextField(
                        text, { text = it },
                        Modifier.fillMaxWidth().focusRequester(field)
                            // (The field would move its cursor.)
                            .onPreviewKeyEvent { it.key == Key.DirectionDown && (it.type != KeyEventType.KeyDown || done.requestFocus()) }
                            .border(2.dp, MaterialTheme.colorScheme.primary, RoundedCornerShape(8.dp)).padding(14.dp),
                        singleLine = true,
                        textStyle = MaterialTheme.typography.titleMedium.copy(color = LocalContentColor.current),
                        cursorBrush = SolidColor(MaterialTheme.colorScheme.primary),
                        visualTransformation = if (secret) PasswordVisualTransformation() else VisualTransformation.None,
                        keyboardOptions = KeyboardOptions(
                            capitalization = KeyboardCapitalization.None, autoCorrectEnabled = false, imeAction = ImeAction.Done,
                            keyboardType = if (secret) KeyboardType.Password else if (address) KeyboardType.Uri else KeyboardType.Text,
                        ),
                        keyboardActions = KeyboardActions(onDone = { onDone(text.text) }),
                    )
                    Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        Button({ onDone(text.text) }, Modifier.focusRequester(done)) { Text("Done") }
                        OutlinedButton(onClose) { Text("Cancel") }
                    }
                }
            }
        }
        LaunchedEffect(Unit) { field.requestFocus() }
    }
}

@Composable
fun Bar(fraction: Float, modifier: Modifier = Modifier) {
    val (on, off) = MaterialTheme.colorScheme.primary to MaterialTheme.colorScheme.secondaryContainer
    Box(modifier.fillMaxWidth().height(6.dp).clip(RoundedCornerShape(3.dp)).background(off)
        .drawBehind { drawRect(on, size = Size(size.width * fraction.coerceIn(0f, 1f), size.height)) })
}

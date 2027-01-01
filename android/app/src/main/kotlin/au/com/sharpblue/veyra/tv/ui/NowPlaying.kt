package au.com.sharpblue.veyra.tv.ui

import android.view.KeyEvent
import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.focusGroup
import androidx.compose.foundation.focusable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.QueueMusic
import androidx.compose.material.icons.filled.Lyrics
import androidx.compose.material.icons.filled.Pause
import androidx.compose.material.icons.filled.PhotoLibrary
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Repeat
import androidx.compose.material.icons.filled.RepeatOne
import androidx.compose.material.icons.filled.Shuffle
import androidx.compose.material.icons.filled.SkipNext
import androidx.compose.material.icons.filled.SkipPrevious
import androidx.compose.material.icons.filled.Tune
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.nativeKeyCode
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onKeyEvent
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.tv.material3.Icon
import androidx.tv.material3.IconButton
import androidx.tv.material3.IconButtonDefaults
import androidx.tv.material3.ListItem
import androidx.tv.material3.ListItemDefaults
import androidx.tv.material3.MaterialTheme
import androidx.tv.material3.Text
import au.com.sharpblue.veyra.tv.core.Effect
import au.com.sharpblue.veyra.tv.core.Format
import au.com.sharpblue.veyra.tv.playback.RepeatMode
import au.com.sharpblue.veyra.tv.playback.VeyraPlayer
import au.com.sharpblue.veyra.tv.slideshow.Slideshow
import kotlinx.coroutines.delay
import kotlin.math.max

@Composable
private fun Control(icon: ImageVector, name: String, size: Dp = 48.dp, on: Boolean = false, modifier: Modifier = Modifier, onClick: () -> Unit) {
    IconButton(onClick, modifier.size(size).semantics { contentDescription = name }, colors = IconButtonDefaults.colors(
        contentColor = if (on) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurface,
        containerColor = Color.Black.copy(alpha = 0.35f),
        focusedContainerColor = MaterialTheme.colorScheme.primary, focusedContentColor = MaterialTheme.colorScheme.onPrimary,
    )) { Icon(icon, null, Modifier.size(size * 0.5f)) }
}

@Composable
private fun Transport(player: VeyraPlayer, first: FocusRequester, onUse: () -> Unit = {}) {
    Control(Icons.Default.SkipPrevious, "Previous") { onUse(); player.previous() }
    Control(if (player.isPlaying) Icons.Default.Pause else Icons.Default.PlayArrow, if (player.isPlaying) "Pause" else "Play", 64.dp,
            modifier = Modifier.focusRequester(first)) { onUse(); player.toggle() }
    Control(Icons.Default.SkipNext, "Next") { onUse(); player.next() }
}

@Composable
fun NowPlayingScreen() {
    val player = LocalGraph.current.player
    val nav = LocalNav.current
    val song = player.current
    val play = remember { FocusRequester() }
    var showQueue by remember { mutableStateOf(false) }
    BackHandler { if (showQueue) showQueue = false else nav.hide(Overlay.NowPlaying) }
    if (song == null) {
        // (A shuffle takes a moment to pick its first song.)
        LaunchedEffect(player.starting) { if (!player.starting) nav.hide(Overlay.NowPlaying) }
        return
    }
    LaunchedEffect(showQueue) { if (!showQueue) runCatching { play.requestFocus() } }
    Row(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.surface).padding(horizontal = 56.dp, vertical = 36.dp).testTag("nowPlaying"),
        Arrangement.spacedBy(44.dp), Alignment.CenterVertically) {
        Cover(song.coverPath, song.coverUrl, Modifier.size(300.dp))
        Column(Modifier.weight(1f)) {
            if (showQueue) Queue(player) else {
                Text(song.title, style = MaterialTheme.typography.headlineLarge, maxLines = 2, overflow = TextOverflow.Ellipsis)
                Text(song.subtitle, Modifier.padding(top = 4.dp), color = dim, style = MaterialTheme.typography.titleMedium, maxLines = 2, overflow = TextOverflow.Ellipsis)
                Spacer(Modifier.height(24.dp))
                Scrubber(player)
                Spacer(Modifier.height(20.dp))
                Row(horizontalArrangement = Arrangement.spacedBy(14.dp), verticalAlignment = Alignment.CenterVertically) {
                    Control(Icons.Default.Shuffle, if (player.queue.shuffle) "Shuffle on" else "Shuffle off", on = player.queue.shuffle) { player.setShuffle(!player.queue.shuffle) }
                    Transport(player, play)
                    val repeat = player.queue.repeat
                    Control(if (repeat == RepeatMode.One) Icons.Default.RepeatOne else Icons.Default.Repeat, "Repeat ${repeat.name.lowercase()}", on = repeat != RepeatMode.Off) { player.cycleRepeat() }
                    Spacer(Modifier.width(8.dp))
                    Control(Icons.AutoMirrored.Default.QueueMusic, "Queue") { showQueue = true }
                    Control(Icons.Default.PhotoLibrary, "Photo slideshow") { nav.show(Overlay.Slideshow) }
                }
                player.error?.let { Text(it, Modifier.padding(top = 16.dp), color = MaterialTheme.colorScheme.error, maxLines = 2) }
            }
        }
    }
}

/** The song's waveform (or a plain line, if it hasn't been measured). Left
 *  and right move through the song, further the longer they're held. */
@Composable
private fun Scrubber(player: VeyraPlayer) {
    var focused by remember { mutableStateOf(false) }
    // Where it's being moved to: the song follows once the arrows rest.
    var target by remember { mutableDoubleStateOf(-1.0) }
    var moves by remember { mutableIntStateOf(0) }
    LaunchedEffect(moves) {
        if (target >= 0) { delay(350); player.seek(target); target = -1.0 }
    }
    LaunchedEffect(player.current?.id) { target = -1.0 }
    val at = if (target >= 0) target else player.elapsed
    fun move(way: Int, repeats: Int): Boolean {
        if (player.duration <= 0) return true
        target = (at + way * if (repeats > 20) 30 else if (repeats > 5) 15 else 5).coerceIn(0.0, max(0.0, player.duration - 1))
        moves++
        return true
    }
    val waveform = player.analysis?.waveform.orEmpty()
    val (played, rest) = MaterialTheme.colorScheme.primary to MaterialTheme.colorScheme.border
    Column {
        Canvas(Modifier.fillMaxWidth().height(64.dp)
            .border(2.dp, if (focused) MaterialTheme.colorScheme.primary else Color.Transparent, RoundedCornerShape(10.dp))
            .onFocusChanged { focused = it.isFocused }
            .onKeyEvent {
                if (it.type != KeyEventType.KeyDown) return@onKeyEvent false
                when (it.key.nativeKeyCode) {
                    KeyEvent.KEYCODE_DPAD_LEFT -> move(-1, it.nativeKeyEvent.repeatCount)
                    KeyEvent.KEYCODE_DPAD_RIGHT -> move(1, it.nativeKeyEvent.repeatCount)
                    KeyEvent.KEYCODE_DPAD_CENTER, KeyEvent.KEYCODE_ENTER -> { player.toggle(); true }
                    else -> false
                }
            }
            .focusable().testTag("scrubber").semantics { contentDescription = "Position, ${Format.time(at)}" }
            .padding(horizontal = 10.dp, vertical = 8.dp)) {
            val done = if (player.duration > 0) (at / player.duration).toFloat().coerceIn(0f, 1f) else 0f
            if (waveform.isEmpty()) {
                val bar = Size(size.width, 6.dp.toPx())
                val top = (size.height - bar.height) / 2
                drawRoundRect(rest, Offset(0f, top), bar, CornerRadius(bar.height))
                drawRoundRect(played, Offset(0f, top), Size(bar.width * done, bar.height), CornerRadius(bar.height))
            } else {
                // Scaled to the song's own range, or a loud one is a solid block.
                val loudest = waveform.max().coerceAtLeast(1)
                val quietest = waveform.sorted()[waveform.size / 10].coerceAtMost(loudest - 24)
                val bars = 110
                val step = size.width / bars
                for (i in 0 until bars) {
                    val level = waveform.subList(i * waveform.size / bars, max(i * waveform.size / bars + 1, (i + 1) * waveform.size / bars)).average()
                    val h = ((level - quietest) / (loudest - quietest)).toFloat().coerceIn(0.06f, 1f) * size.height
                    drawRoundRect(if ((i + 0.5f) / bars <= done) played else rest, Offset(i * step, (size.height - h) / 2), Size(step * 0.6f, h), CornerRadius(step * 0.3f))
                }
            }
        }
        Row(Modifier.fillMaxWidth().padding(horizontal = 10.dp, vertical = 4.dp), Arrangement.SpaceBetween) {
            Text(Format.time(at), color = dim, style = MaterialTheme.typography.bodySmall)
            Text("-" + Format.time(max(0.0, player.duration - at)), color = dim, style = MaterialTheme.typography.bodySmall)
        }
    }
}

@Composable
private fun Queue(player: VeyraPlayer) {
    val list = rememberLazyListState(max(0, player.queue.index - 1))
    val now = remember { FocusRequester() }
    val started = remember { player.queue.index }
    var menu by remember { mutableIntStateOf(-1) }
    Text("Queue", Modifier.padding(bottom = 10.dp), style = MaterialTheme.typography.headlineSmall)
    LazyColumn(Modifier.fillMaxSize().focusGroup(), list, verticalArrangement = Arrangement.spacedBy(2.dp)) {
        itemsIndexed(player.queue.items) { i, song ->
            val playing = i == player.queue.index
            ListItem(
                selected = playing, onClick = { player.skipTo(i) }, onLongClick = { menu = i },
                modifier = if (i == started) Modifier.focusRequester(now) else Modifier,
                scale = ListItemDefaults.scale(focusedScale = 1f),
                colors = ListItemDefaults.colors(
                    contentColor = if (i < player.queue.index) dim else MaterialTheme.colorScheme.onSurface,
                    focusedContainerColor = MaterialTheme.colorScheme.primaryContainer, focusedContentColor = MaterialTheme.colorScheme.onPrimaryContainer,
                    selectedContainerColor = MaterialTheme.colorScheme.secondaryContainer, selectedContentColor = MaterialTheme.colorScheme.primary,
                    focusedSelectedContainerColor = MaterialTheme.colorScheme.primaryContainer, focusedSelectedContentColor = MaterialTheme.colorScheme.onPrimaryContainer,
                ),
                headlineContent = { Text(song.title, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                supportingContent = { Text(song.subtitle, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                trailingContent = { Text(Format.duration(song.duration)) },
            )
        }
    }
    LaunchedEffect(Unit) { delay(50); runCatching { now.requestFocus() } }
    if (menu >= 0) {
        val i = menu
        Menu(player.queue.items.getOrNull(i)?.title ?: "", { menu = -1 }, listOfNotNull(
            MenuItem("Play Now") { player.skipTo(i) },
            if (i != player.queue.index) MenuItem("Remove from Queue") { player.remove(i) } else null,
        ))
    }
}

/** The pictures, full screen. Any button brings up the controls. */
@Composable
fun SlideshowScreen() {
    val graph = LocalGraph.current
    val nav = LocalNav.current
    val player = graph.player
    val settings = graph.settings
    var controls by remember { mutableStateOf(false) }
    var touches by remember { mutableIntStateOf(0) }
    var picking by remember { mutableStateOf(false) }
    val screen = remember { FocusRequester() }
    val play = remember { FocusRequester() }
    val view = LocalView.current
    BackHandler { if (controls) controls = false else nav.hide(Overlay.Slideshow) }
    LaunchedEffect(controls) { runCatching { if (controls) { delay(50); play.requestFocus() } else screen.requestFocus() } }
    LaunchedEffect(touches, controls, picking) { if (controls && !picking) { delay(6_000); controls = false } }
    // No screensaver, but only while there's music to watch.
    DisposableEffect(player.isPlaying) {
        view.keepScreenOn = player.isPlaying
        onDispose { view.keepScreenOn = false }
    }
    Box(Modifier.fillMaxSize().background(Color.Black).testTag("slideshow").onPreviewKeyEvent { touches++; false }) {
        AndroidView({ Slideshow(it, graph) }, Modifier.fillMaxSize(), onRelease = { it.close() })
        Box(Modifier.fillMaxSize().focusRequester(screen).onKeyEvent {
            if (controls || it.type != KeyEventType.KeyDown) return@onKeyEvent false
            when (it.key.nativeKeyCode) {
                KeyEvent.KEYCODE_DPAD_CENTER, KeyEvent.KEYCODE_ENTER, KeyEvent.KEYCODE_DPAD_UP, KeyEvent.KEYCODE_DPAD_DOWN -> { controls = true; true }
                KeyEvent.KEYCODE_DPAD_RIGHT -> { player.next(); true }
                KeyEvent.KEYCODE_DPAD_LEFT -> { player.previous(); true }
                else -> false
            }
        }.focusable(!controls))
        AnimatedVisibility(controls, Modifier.align(Alignment.BottomCenter).padding(bottom = 36.dp), fadeIn(), fadeOut()) {
            Column(Modifier.background(Color(0xD90E0B14), RoundedCornerShape(24.dp)).padding(horizontal = 28.dp, vertical = 18.dp),
                   Arrangement.spacedBy(12.dp), Alignment.CenterHorizontally) {
                player.current?.let { Text("${it.title} · ${it.artist ?: ""}", maxLines = 1, style = MaterialTheme.typography.titleMedium) }
                Row(horizontalArrangement = Arrangement.spacedBy(14.dp), verticalAlignment = Alignment.CenterVertically) {
                    Transport(player, play) { touches++ }
                    Spacer(Modifier.width(8.dp))
                    Control(Icons.Default.Lyrics, if (settings.showsLyrics) "Lyrics on" else "Lyrics off", on = settings.showsLyrics) { settings.showsLyrics = !settings.showsLyrics }
                    Control(Icons.Default.Tune, "Effect: ${settings.effect.title}") { picking = true }
                    Text(settings.effect.title, color = dim)
                }
            }
        }
    }
    if (picking) Menu("Effect", { picking = false }, Effect.entries.map { e -> MenuItem(e.title, e == settings.effect) { settings.effect = e } })
}

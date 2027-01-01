package au.com.sharpblue.veyra.tv.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.AutoAwesome
import androidx.compose.material.icons.filled.Check
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.tv.material3.Button
import androidx.tv.material3.Icon
import androidx.tv.material3.MaterialTheme
import androidx.tv.material3.OutlinedButton
import androidx.tv.material3.Text
import au.com.sharpblue.veyra.tv.core.AlbumListType
import au.com.sharpblue.veyra.tv.core.Collection
import au.com.sharpblue.veyra.tv.core.Format
import au.com.sharpblue.veyra.tv.core.Genre
import au.com.sharpblue.veyra.tv.core.SmartList
import au.com.sharpblue.veyra.tv.core.SmartRule
import au.com.sharpblue.veyra.tv.playback.PlaySource
import kotlinx.coroutines.launch

@Composable
fun SmartListsScreen() {
    val graph = LocalGraph.current
    val nav = LocalNav.current
    Page("Smart Lists", "Looked up again at every sync, so new music that fits arrives by itself",
         actions = { Button({ nav.open(Screen.SmartEditor(null, "", SmartRule())) }, Modifier.remembersFocus("new")) { Text("New") } }) {
        Loaded(graph.sync.revision, load = { graph.music.smartLists() }) { lists ->
            PageList {
                itemsIndexed(lists, key = { _, l -> l.id }) { i, l ->
                    Line("${l.id}", l.name, l.description, first = i == 0, trailing = { SyncedMark(l.synced) },
                         leading = { Icon(Icons.Default.AutoAwesome, null, Modifier.size(24.dp), tint = MaterialTheme.colorScheme.primary) },
                    ) { nav.open(Screen.SmartListSongs(l)) }
                }
            }
        }
    }
}

@Composable
fun SmartListSongsScreen(opened: SmartList) {
    val graph = LocalGraph.current
    val nav = LocalNav.current
    // It may have been edited since.
    Loaded(graph.sync.revision, load = {
        val list = graph.music.smartLists().firstOrNull { it.id == opened.id }
        list to list?.let { graph.music.smartPreview(it.rule) }
    }) { (list, preview) ->
        if (list == null || preview == null) {
            LaunchedEffect(Unit) { nav.back() }
            return@Loaded
        }
        Page(list.name, "${Format.songs(preview.count)} · about ${Format.bytes(preview.bytes)} to download", actions = {
            OutlinedButton({ nav.open(Screen.SmartEditor(list.id, list.name, list.rule)) }, Modifier.remembersFocus("edit")) { Text("Edit") }
            SyncButton("smart", "${list.id}", list.name, list.description, initially = list.synced)
        }) { PageList { songs(preview.songs, PlaySource.Cycle(Collection.smart(list.id))) } }
    }
}

/** What's being made or changed, and whether it makes sense yet. */
class SmartDraft(val id: Int?, name: String, rule: SmartRule) {
    var name by mutableStateOf(name)
    var list by mutableStateOf(rule.list)
    var limit by mutableStateOf(rule.limit)
    var byYear by mutableStateOf(rule.fromYear != null || rule.toYear != null)
    var from by mutableStateOf(rule.fromYear ?: 1980)
    var to by mutableStateOf(rule.toYear ?: 1989)
    val genres = mutableStateListOf<String>().apply { addAll(rule.genres.orEmpty()) }

    val rule get() = SmartRule(
        genres.toList().ifEmpty { null }, if (byYear) minOf(from, to) else null, if (byYear) maxOf(from, to) else null, list, limit,
    )
    /** A rule needs something to draw from. */
    val isValid get() = list != null || byYear || genres.isNotEmpty()
    val canSave get() = isValid && name.isNotBlank()
    fun toggle(genre: String) { if (!genres.remove(genre)) genres += genre }
}

@Composable
fun SmartEditorScreen(opened: Screen.SmartEditor) {
    val graph = LocalGraph.current
    val nav = LocalNav.current
    val scope = rememberCoroutineScope()
    val draft = LocalEntry.current!!.keep { SmartDraft(opened.id, opened.name, opened.rule) }
    var genres by remember { mutableStateOf<List<Genre>?>(null) }
    var syncNow by remember { mutableStateOf(true) }
    var said by remember { mutableStateOf<String?>(null) }
    var deleting by remember { mutableStateOf(false) }
    LaunchedEffect(Unit) { genres = runCatching { graph.music.genres() }.getOrDefault(emptyList()) }

    fun save() = scope.launch {
        try {
            val id = graph.music.saveSmartList(draft.id, draft.name.trim(), draft.rule)
            if (draft.id == null && syncNow) graph.sync.add("smart", "$id", draft.name.trim()) else {
                graph.sync.changed()
                if (draft.id != null) graph.sync.start()
            }
            nav.back()
        } catch (e: Exception) {
            said = e.message
        }
    }

    Page(if (draft.id == null) "New Smart List" else "Edit Smart List", said, actions = {
        if (draft.id != null) OutlinedButton({ deleting = true }, Modifier.remembersFocus("delete")) { Text("Delete") }
        Button({ save() }, Modifier.remembersFocus("save"), enabled = draft.canSave) { Text("Save") }
    }) {
        PageList {
            item { TextLine("name", "Name", draft.name, "e.g. 80s Rock", first = true) { draft.name = it } }
            item {
                ChoiceLine("list", "Draw from", draft.list,
                           listOf(null, AlbumListType.Newest, AlbumListType.Frequent, AlbumListType.Recent, AlbumListType.Starred, AlbumListType.Highest),
                           { it?.title ?: "Whole library" }) { draft.list = it }
            }
            item { SwitchLine("years", "Only certain years", draft.byYear) { draft.byYear = it } }
            if (draft.byYear) {
                item { StepButtons("from", "From", "${draft.from}") { draft.from = (draft.from + it).coerceIn(1900, 2100) } }
                item { StepButtons("to", "To", "${draft.to}") { draft.to = (draft.to + it).coerceIn(1900, 2100) } }
                item {
                    Row(Modifier.padding(horizontal = 16.dp, vertical = 4.dp), Arrangement.spacedBy(8.dp)) {
                        listOf(1960, 1970, 1980, 1990, 2000, 2010).forEach { d ->
                            OutlinedButton({ draft.from = d; draft.to = d + 9 }, Modifier.remembersFocus("$d")) { Text("${"%02d".format(d % 100)}s") }
                        }
                    }
                }
            }
            item { StepButtons("limit", "Most songs", "${draft.limit}") { draft.limit = (draft.limit + it * 25).coerceIn(25, 5000) } }
            item { Note("If more songs match, Veyra picks a sample and keeps the same songs from one sync to the next.") }
            item {
                IconLine("check", "Check What Matches", Icons.Default.Check, enabled = draft.isValid) {
                    said = "Checking…"
                    scope.launch {
                        said = runCatching { graph.music.smartPreview(draft.rule) }
                            .fold({ "${Format.songs(it.count)} · about ${Format.bytes(it.bytes)}" }, { it.message })
                    }
                }
            }
            if (draft.id == null) item { SwitchLine("sync", "Sync to this TV", syncNow) { syncNow = it } }
            item { SectionTitle("Genres") }
            item { Note(if (genres == null) "Loading…" else "Pick none for any genre. Combined tags count: “Rock” also finds songs tagged “Classic Rock; Rock; Pop”.") }
            itemsIndexed(genres.orEmpty(), key = { _, g -> "g ${g.value}" }) { _, g ->
                Line("g ${g.value}", g.value, Format.songs(g.songCount ?: 0),
                     trailing = { if (g.value in draft.genres) Icon(Icons.Default.Check, "Picked", tint = MaterialTheme.colorScheme.primary) }) { draft.toggle(g.value) }
            }
        }
    }
    if (deleting) Menu("Delete “${draft.name}”?", { deleting = false }, listOf(
        MenuItem("Keep It") {},
        MenuItem("Delete Smart List") {
            scope.launch {
                runCatching { graph.music.deleteSmartList(draft.id!!) }.onSuccess { graph.sync.changed(); nav.back() }.onFailure { said = it.message }
            }
        },
    ))
}

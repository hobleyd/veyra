package au.com.sharpblue.veyra.tv.core

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/** How far something has got in the sync that's running. */
sealed interface ItemProgress {
    data object Counting : ItemProgress
    data class Downloading(val fraction: Float) : ItemProgress
}

/** Starts syncs, follows them, and bumps [revision] when the library changes. */
class SyncMonitor(
    private val music: MusicService,
    private val settings: Settings,
    private val scope: CoroutineScope,
    /** Keeps the app alive while a sync runs (a foreground service). */
    private val keepAlive: () -> Unit = {},
) {
    var status by mutableStateOf(SyncStatus())
        private set
    /** Screens reload on this. */
    var revision by mutableIntStateOf(0)
        private set
    var items by mutableStateOf<Map<Int, SyncItem>>(emptyMap())
        private set
    var lastError by mutableStateOf<String?>(null)
        private set
    private var polling = false

    /** The sync Veyra does by itself when it opens, if the settings allow. */
    fun autoStart() {
        if (settings.autoSync && settings.server.isComplete) {
            scope.launch { if (runCatching { music.syncItems() }.getOrNull()?.isNotEmpty() == true) startNow() }
        }
    }

    fun start() { scope.launch { startNow() } }
    fun cancel() { scope.launch { runCatching { music.cancelSync() } } }

    private suspend fun startNow() {
        try {
            music.startSync()
            lastError = null
            if (!status.running) status = SyncStatus(running = true, phase = "checking")
            keepAlive()
            poll()
        } catch (e: EngineException) {
            lastError = e.message
        }
    }

    suspend fun add(kind: String, ref: String, name: String, subtitle: String? = null, coverArt: String? = null): Int {
        val id = music.addSyncItem(kind, ref, name, subtitle, coverArt)
        changed()
        start() // in its own time: whoever asked may be gone by then
        return id
    }

    /** Also deletes its songs, unless something else that syncs wants them. */
    suspend fun remove(id: Int) {
        music.removeSyncItem(id)
        changed()
    }

    fun changed() { revision++ }

    /** Null when it isn't waiting on a sync. */
    fun progress(id: Int): ItemProgress? {
        if (!status.running) return null
        val item = items[id]
        if (item?.syncedAt == null || item.songCount == 0) return ItemProgress.Counting
        return if (item.downloaded < item.songCount) ItemProgress.Downloading(item.downloaded.toFloat() / item.songCount) else null
    }

    private fun poll() {
        if (polling) return
        polling = true
        scope.launch {
            var lastDone = -1
            var tick = 0
            while (true) {
                val s = runCatching { music.syncStatus() }.getOrNull() ?: break
                status = s
                if (tick++ % 2 == 0) refreshItems()
                // Let lists show songs as they arrive, not only at the end.
                if (s.phase == "downloading" && s.done != lastDone && s.done % 10 == 0) {
                    lastDone = s.done
                    changed()
                }
                if (!s.running) break
                delay(500)
            }
            refreshItems()
            polling = false
            changed()
        }
    }

    private suspend fun refreshItems() {
        runCatching { music.syncItems() }.onSuccess { list -> items = list.associateBy { it.id } }
    }
}

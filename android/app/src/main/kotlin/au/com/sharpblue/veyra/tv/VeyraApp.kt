package au.com.sharpblue.veyra.tv

import android.app.Application
import android.content.Context
import android.content.Intent
import androidx.core.content.ContextCompat
import au.com.sharpblue.veyra.tv.core.KeystoreVault
import au.com.sharpblue.veyra.tv.core.MusicService
import au.com.sharpblue.veyra.tv.core.ServerSettings
import au.com.sharpblue.veyra.tv.core.Settings
import au.com.sharpblue.veyra.tv.core.SyncMonitor
import au.com.sharpblue.veyra.tv.core.Vault
import au.com.sharpblue.veyra.tv.playback.PlaybackService
import au.com.sharpblue.veyra.tv.playback.SyncService
import au.com.sharpblue.veyra.tv.playback.VeyraPlayer
import kotlinx.coroutines.MainScope
import java.io.File

/** The parts of the app that outlive its screen. */
class Graph(private val context: Context, vault: Vault = KeystoreVault()) {
    val scope = MainScope()
    private val dataDir = File(context.filesDir, "Veyra")
    val music = MusicService(dataDir)
    val settings = Settings(context, vault)
    val sync = SyncMonitor(music, settings, scope) {
        ContextCompat.startForegroundService(context, Intent(context, SyncService::class.java))
    }

    init { configure(settings.server) }

    val player = VeyraPlayer(context, music, settings, scope, dataDir) {
        runCatching { context.startService(Intent(context, PlaybackService::class.java)) }
    }

    /** Only touches the engine's database, so it's quick. */
    fun configure(server: ServerSettings) {
        runCatching { music.callNow("configure", "url" to server.url, "username" to server.username, "password" to server.password) }
    }
}

open class VeyraApp : Application() {
    open val graph by lazy { Graph(this) }
}

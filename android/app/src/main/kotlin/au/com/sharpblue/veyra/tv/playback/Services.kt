package au.com.sharpblue.veyra.tv.playback

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.annotation.OptIn
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.media3.common.ForwardingPlayer
import androidx.media3.common.Player
import androidx.media3.common.util.UnstableApi
import androidx.media3.session.MediaSession
import androidx.media3.session.MediaSessionService
import au.com.sharpblue.veyra.tv.MainActivity
import au.com.sharpblue.veyra.tv.R
import au.com.sharpblue.veyra.tv.VeyraApp
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

private fun openApp(context: Context) = PendingIntent.getActivity(
    context, 0, Intent(context, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
)

/** Keeps the music playing behind other apps, and takes the remote's
 *  play, pause and skip buttons. */
class PlaybackService : MediaSessionService() {
    private var session: MediaSession? = null

    override fun onCreate() {
        super.onCreate()
        val player = (application as VeyraApp).graph.player
        session = MediaSession.Builder(this, QueueControls(player)).setSessionActivity(openApp(this)).build().also(::addSession)
    }

    override fun onGetSession(info: MediaSession.ControllerInfo) = session

    override fun onTaskRemoved(rootIntent: Intent?) {
        (application as VeyraApp).graph.player.pause()
        stopSelf()
    }

    override fun onDestroy() {
        session?.release()
        session = null
        super.onDestroy()
    }
}

/** ExoPlayer only has the one song; skipping is the queue's business. */
@OptIn(UnstableApi::class)
private class QueueControls(private val veyra: VeyraPlayer) : ForwardingPlayer(veyra.exo) {
    private val added = intArrayOf(
        Player.COMMAND_SEEK_TO_NEXT, Player.COMMAND_SEEK_TO_PREVIOUS,
        Player.COMMAND_SEEK_TO_NEXT_MEDIA_ITEM, Player.COMMAND_SEEK_TO_PREVIOUS_MEDIA_ITEM,
    )

    override fun getAvailableCommands(): Player.Commands = super.getAvailableCommands().buildUpon().addAll(*added).build()
    override fun isCommandAvailable(command: Int) = command in added || super.isCommandAvailable(command)
    override fun hasNextMediaItem() = true
    override fun hasPreviousMediaItem() = true
    override fun play() = veyra.resume()
    override fun pause() = veyra.pause()
    override fun setPlayWhenReady(playWhenReady: Boolean) = if (playWhenReady) veyra.resume() else veyra.pause()
    override fun seekToNext() = veyra.next()
    override fun seekToNextMediaItem() = veyra.next()
    override fun seekToPrevious() = veyra.previous()
    override fun seekToPreviousMediaItem() = veyra.previous()
    override fun seekTo(positionMs: Long) = veyra.seek(positionMs / 1000.0)
    override fun stop() = veyra.pause()
}

/** Keeps a sync going when the app isn't on screen. */
class SyncService : Service() {
    private val scope = CoroutineScope(Dispatchers.Main + SupervisorJob())

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val type = if (Build.VERSION.SDK_INT >= 29) ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC else 0
        ServiceCompat.startForeground(this, 2, notice("Syncing music"), type)
        val sync = (application as VeyraApp).graph.sync
        scope.launch {
            val manager = getSystemService(NotificationManager::class.java)
            while (sync.status.running) {
                manager.notify(2, notice(sync.status.phaseTitle))
                delay(2_000)
            }
            stopSelf()
        }
        return START_NOT_STICKY
    }

    /** Android's daily limit on this. The next sync carries on from here. */
    override fun onTimeout(startId: Int, fgsType: Int) {
        (application as VeyraApp).graph.sync.cancel()
        stopSelf()
    }

    override fun onDestroy() {
        scope.cancel()
        super.onDestroy()
    }

    private fun notice(text: String): Notification {
        getSystemService(NotificationManager::class.java)
            .createNotificationChannel(NotificationChannel("sync", "Syncing", NotificationManager.IMPORTANCE_LOW))
        return NotificationCompat.Builder(this, "sync").setSmallIcon(R.drawable.ic_note).setContentTitle("Veyra")
            .setContentText(text).setOngoing(true).setContentIntent(openApp(this)).build()
    }
}

package __PACKAGE__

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
import androidx.core.app.NotificationCompat

/**
 * Keeps the video / song playing when SDM is left. Shows a small notification
 * with the name and Pause / Stop buttons.
 */
class PlaybackService : Service() {
    companion object {
        const val CHANNEL = "sdm_playback"
        const val NOTIF_ID = 7421

        /** Pause / Stop pressed in the notification -> sent on to the player. */
        @Volatile
        var onAction: ((String) -> Unit)? = null
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            "toggle" -> {
                onAction?.invoke("toggle")
                return START_NOT_STICKY
            }
            "stop" -> {
                onAction?.invoke("stop")
                stopForeground(true)
                stopSelf()
                return START_NOT_STICKY
            }
        }
        val title = intent?.getStringExtra("title") ?: "SDM"
        val playing = intent?.getBooleanExtra("playing", true) ?: true
        val n = build(title, playing)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(NOTIF_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK)
        } else {
            startForeground(NOTIF_ID, n)
        }
        return START_NOT_STICKY
    }

    private fun act(name: String, code: Int): PendingIntent {
        val i = Intent(this, PlaybackService::class.java).setAction(name)
        return PendingIntent.getService(this, code, i,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
    }

    private fun build(title: String, playing: Boolean): Notification {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            if (nm.getNotificationChannel(CHANNEL) == null) {
                val ch = NotificationChannel(CHANNEL, "Playback", NotificationManager.IMPORTANCE_LOW)
                ch.setSound(null, null)
                nm.createNotificationChannel(ch)
            }
        }
        val open = packageManager.getLaunchIntentForPackage(packageName)
        val openPi = PendingIntent.getActivity(this, 0, open,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val b = NotificationCompat.Builder(this, CHANNEL)
            .setSmallIcon(android.R.drawable.ic_media_play)
            .setContentTitle(title)
            .setContentText(if (playing) "SDM · playing" else "SDM · paused")
            .setContentIntent(openPi)
            .setOngoing(playing)
            .setOnlyAlertOnce(true)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .addAction(
                if (playing) android.R.drawable.ic_media_pause else android.R.drawable.ic_media_play,
                if (playing) "Pause" else "Play", act("toggle", 1))
            .addAction(android.R.drawable.ic_menu_close_clear_cancel, "Stop", act("stop", 2))
        return b.build()
    }
}

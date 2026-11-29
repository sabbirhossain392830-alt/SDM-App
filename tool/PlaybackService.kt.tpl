package __PACKAGE__

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.media.MediaMetadata
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.os.Build
import android.os.IBinder
import android.os.SystemClock

/**
 * Keeps the video / song playing when SDM is left, with a normal media
 * notification: name, seek bar, previous / pause / next.
 */
@Suppress("DEPRECATION")
class PlaybackService : Service() {
    companion object {
        const val CHANNEL = "sdm_playback"
        const val CHANNEL2 = "sdm_playback_controls"
        const val NOTIF_ID = 7421
        const val NOTIF_ID2 = 7422

        /** Buttons of the notification -> sent on to the player. */
        @Volatile
        var onAction: ((String) -> Unit)? = null
    }

    private var session: MediaSession? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        val s = MediaSession(this, "SDM")
        s.setCallback(object : MediaSession.Callback() {
            override fun onPlay() { onAction?.invoke("toggle") }
            override fun onPause() { onAction?.invoke("toggle") }
            override fun onSkipToNext() { onAction?.invoke("next") }
            override fun onSkipToPrevious() { onAction?.invoke("prev") }
            override fun onSeekTo(pos: Long) { onAction?.invoke("seek:$pos") }
            override fun onStop() { onAction?.invoke("stop") }
        })
        s.isActive = true
        session = s
    }

    override fun onDestroy() {
        try {
            (getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager).cancel(NOTIF_ID2)
        } catch (e: Exception) {}
        session?.release()
        session = null
        super.onDestroy()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            "toggle", "next", "prev" -> {
                onAction?.invoke(intent.action!!)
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
        val pos = intent?.getLongExtra("pos", 0L) ?: 0L
        val dur = intent?.getLongExtra("dur", 0L) ?: 0L
        val speed = intent?.getFloatExtra("speed", 1f) ?: 1f
        val hasPrev = intent?.getBooleanExtra("hasPrev", false) ?: false
        val hasNext = intent?.getBooleanExtra("hasNext", false) ?: false
        val n = build(title, playing, pos, dur, speed, hasPrev, hasNext)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(NOTIF_ID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK)
        } else {
            startForeground(NOTIF_ID, n)
        }
        // Android 13+ moves a media notification into the quick-settings player
        // and hides it from the notification list: show a plain one there too.
        if (Build.VERSION.SDK_INT >= 33) postShade(title, playing)
        return START_NOT_STICKY
    }

    private fun postShade(title: String, playing: Boolean) {
        try {
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            if (nm.getNotificationChannel(CHANNEL2) == null) {
                val ch = NotificationChannel(CHANNEL2, "Playback controls", NotificationManager.IMPORTANCE_LOW)
                ch.setSound(null, null)
                nm.createNotificationChannel(ch)
            }
            val open = packageManager.getLaunchIntentForPackage(packageName)
            val openPi = PendingIntent.getActivity(this, 0, open,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
            val b = Notification.Builder(this, CHANNEL2)
                .setSmallIcon(android.R.drawable.ic_media_play)
                .setContentTitle(title)
                .setContentText(if (playing) "SDM · playing" else "SDM · paused")
                .setContentIntent(openPi)
                .setOngoing(playing)
                .setOnlyAlertOnce(true)
                .setShowWhen(false)
                .addAction(android.R.drawable.ic_media_previous, "Previous", act("prev", 3))
                .addAction(
                    if (playing) android.R.drawable.ic_media_pause else android.R.drawable.ic_media_play,
                    if (playing) "Pause" else "Play", act("toggle", 1))
                .addAction(android.R.drawable.ic_media_next, "Next", act("next", 4))
                .addAction(android.R.drawable.ic_menu_close_clear_cancel, "Stop", act("stop", 2))
            nm.notify(NOTIF_ID2, b.build())
        } catch (e: Exception) {}
    }

    private fun act(name: String, code: Int): PendingIntent {
        val i = Intent(this, PlaybackService::class.java).setAction(name)
        return PendingIntent.getService(this, code, i,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
    }

    private fun build(
        title: String, playing: Boolean, pos: Long, dur: Long, speed: Float,
        hasPrev: Boolean, hasNext: Boolean
    ): Notification {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            if (nm.getNotificationChannel(CHANNEL) == null) {
                val ch = NotificationChannel(CHANNEL, "Playback", NotificationManager.IMPORTANCE_LOW)
                ch.setSound(null, null)
                nm.createNotificationChannel(ch)
            }
        }
        val s = session
        if (s != null) {
            var actions = PlaybackState.ACTION_PLAY or PlaybackState.ACTION_PAUSE or
                PlaybackState.ACTION_PLAY_PAUSE or PlaybackState.ACTION_SEEK_TO or
                PlaybackState.ACTION_STOP or PlaybackState.ACTION_SKIP_TO_PREVIOUS
            if (hasNext) actions = actions or PlaybackState.ACTION_SKIP_TO_NEXT
            s.setPlaybackState(
                PlaybackState.Builder()
                    .setActions(actions)
                    .setState(
                        if (playing) PlaybackState.STATE_PLAYING else PlaybackState.STATE_PAUSED,
                        pos, if (playing) speed else 0f, SystemClock.elapsedRealtime())
                    .build())
            s.setMetadata(
                MediaMetadata.Builder()
                    .putString(MediaMetadata.METADATA_KEY_TITLE, title)
                    .putString(MediaMetadata.METADATA_KEY_ARTIST, "SDM")
                    .putLong(MediaMetadata.METADATA_KEY_DURATION, dur)
                    .build())
        }
        val open = packageManager.getLaunchIntentForPackage(packageName)
        val openPi = PendingIntent.getActivity(this, 0, open,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val b = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O)
            Notification.Builder(this, CHANNEL) else Notification.Builder(this)
        b.setSmallIcon(android.R.drawable.ic_media_play)
            .setContentTitle(title)
            .setContentText("SDM")
            .setContentIntent(openPi)
            .setOngoing(playing)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .addAction(android.R.drawable.ic_media_previous, "Previous", act("prev", 3))
            .addAction(
                if (playing) android.R.drawable.ic_media_pause else android.R.drawable.ic_media_play,
                if (playing) "Pause" else "Play", act("toggle", 1))
            .addAction(android.R.drawable.ic_media_next, "Next", act("next", 4))
            .addAction(android.R.drawable.ic_menu_close_clear_cancel, "Stop", act("stop", 2))
        val style = Notification.MediaStyle().setShowActionsInCompactView(0, 1, 2)
        if (s != null) style.setMediaSession(s.sessionToken)
        b.setStyle(style)
        return b.build()
    }
}

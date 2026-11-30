package com.eidnoat.reader.tts

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.os.Build
import androidx.annotation.OptIn
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.session.MediaSession
import androidx.media3.session.MediaSessionService
import androidx.media3.session.MediaStyleNotificationHelper
import com.eidnoat.reader.MainActivity
import com.eidnoat.reader.R
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch

/** Owns the ExoPlayer + MediaSession and keeps a real mediaPlayback foreground notification alive. */
class TtsPlaybackService : MediaSessionService() {
    companion object {
        const val ACTION_START = "com.eidnoat.reader.tts.ACTION_START"
        const val ACTION_STOP = "com.eidnoat.reader.tts.ACTION_STOP"
        const val ACTION_TOGGLE_PAUSE = "com.eidnoat.reader.tts.ACTION_TOGGLE_PAUSE"
        const val ACTION_PREV = "com.eidnoat.reader.tts.ACTION_PREV"
        const val ACTION_NEXT = "com.eidnoat.reader.tts.ACTION_NEXT"

        private const val CHANNEL_ID = "reader_tts_playback"
        private const val NOTIFICATION_ID = 1001
    }

    private val serviceScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var session: MediaSession? = null
    private var isForeground: Boolean = false

    override fun onCreate() {
        super.onCreate()
        ensureNotificationChannel()

        val player = ExoPlayer.Builder(this)
            .setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(C.USAGE_MEDIA)
                    .setContentType(C.AUDIO_CONTENT_TYPE_SPEECH)
                    .build(),
                true,
            )
            .setWakeMode(C.WAKE_MODE_NETWORK)
            .setHandleAudioBecomingNoisy(true)
            .build()

        val createdSession = MediaSession.Builder(this, player)
            .setSessionActivity(openAppPendingIntent())
            .build()
        session = createdSession
        addSession(createdSession)
        TtsPlayer.attach(player)

        serviceScope.launch {
            TtsPlayer.state.collect {
                syncForegroundNotification(forceForeground = false)
            }
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_STOP -> {
                TtsPlayer.stopFromService()
                stopForegroundCompat()
                stopSelf()
                return START_NOT_STICKY
            }
            ACTION_TOGGLE_PAUSE -> {
                syncForegroundNotification(forceForeground = !isForeground)
                TtsPlayer.togglePause()
            }
            ACTION_PREV -> {
                syncForegroundNotification(forceForeground = !isForeground)
                TtsPlayer.prevSentence()
            }
            ACTION_NEXT -> {
                syncForegroundNotification(forceForeground = !isForeground)
                TtsPlayer.nextSentence()
            }
            else -> syncForegroundNotification(forceForeground = true)
        }
        return super.onStartCommand(intent, flags, startId)
    }

    @OptIn(UnstableApi::class)
    override fun onUpdateNotification(session: MediaSession, startInForegroundRequired: Boolean) {
        syncForegroundNotification(forceForeground = startInForegroundRequired)
    }

    override fun onGetSession(controllerInfo: MediaSession.ControllerInfo): MediaSession? = session

    override fun onTaskRemoved(rootIntent: Intent?) {
        val p = session?.player
        val st = TtsPlayer.state.value
        if (!st.active && !st.previewing && (p == null || !p.playWhenReady || p.mediaItemCount == 0)) {
            stopForegroundCompat()
            stopSelf()
        }
    }

    override fun onDestroy() {
        serviceScope.cancel()
        TtsPlayer.detach()
        stopForegroundCompat()
        session?.run {
            removeSession(this)
            player.release()
            release()
        }
        session = null
        super.onDestroy()
    }

    private fun ensureNotificationChannel() {
        val nm = getSystemService(NotificationManager::class.java) ?: return
        val channel = NotificationChannel(
            CHANNEL_ID,
            getString(R.string.tts_notification_channel_name),
            NotificationManager.IMPORTANCE_LOW,
        ).apply {
            setShowBadge(false)
            setSound(null, null)
        }
        nm.createNotificationChannel(channel)
    }

    private fun openAppPendingIntent(): PendingIntent {
        val intent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        return PendingIntent.getActivity(
            this,
            0,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    private fun serviceActionPendingIntent(action: String, requestCode: Int): PendingIntent {
        val intent = Intent(this, TtsPlaybackService::class.java).setAction(action)
        return PendingIntent.getService(
            this,
            requestCode,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    @OptIn(UnstableApi::class)
    private fun syncForegroundNotification(forceForeground: Boolean) {
        val st = TtsPlayer.state.value
        val keepForeground = forceForeground || st.active || st.previewing
        if (!keepForeground) {
            stopForegroundCompat()
            return
        }

        val contentText = when {
            st.preparing -> getString(R.string.tts_synthesizing)
            !st.playing && st.active -> getString(R.string.tts_notification_paused)
            st.currentText.isNotBlank() -> st.currentText
            else -> getString(R.string.tts_panel_title)
        }

        val builder = NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_launcher_monochrome)
            .setContentTitle(st.bookTitle.ifBlank { getString(R.string.app_name) })
            .setContentText(contentText)
            .setContentIntent(openAppPendingIntent())
            .setOngoing(st.active || st.previewing || st.playing)
            .setOnlyAlertOnce(true)
            .setSilent(true)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setCategory(NotificationCompat.CATEGORY_TRANSPORT)
            .apply {
                TtsPlayer.currentArtworkBitmap?.let { bmp ->
                    if (!bmp.isRecycled) {
                        setLargeIcon(bmp)
                    }
                }
            }
            .addAction(
                android.R.drawable.ic_media_previous,
                getString(R.string.tts_prev_sentence),
                serviceActionPendingIntent(ACTION_PREV, 1),
            )
            .addAction(
                if (st.playing) android.R.drawable.ic_media_pause else android.R.drawable.ic_media_play,
                getString(if (st.playing) R.string.tts_pause else R.string.tts_resume),
                serviceActionPendingIntent(ACTION_TOGGLE_PAUSE, 2),
            )
            .addAction(
                android.R.drawable.ic_media_next,
                getString(R.string.tts_next_sentence),
                serviceActionPendingIntent(ACTION_NEXT, 3),
            )
            .addAction(
                android.R.drawable.ic_menu_close_clear_cancel,
                getString(R.string.tts_stop),
                serviceActionPendingIntent(ACTION_STOP, 4),
            )

        session?.let { activeSession ->
            builder.setStyle(
                MediaStyleNotificationHelper.MediaStyle(activeSession)
                    .setShowActionsInCompactView(0, 1, 2),
            )
        }

        val notification = builder.build()
        if (!isForeground || forceForeground) {
            val fgsType = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK
            } else {
                0
            }
            ServiceCompat.startForeground(this, NOTIFICATION_ID, notification, fgsType)
            isForeground = true
        } else {
            val canNotify = Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU ||
                ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS) ==
                PackageManager.PERMISSION_GRANTED
            if (canNotify) {
                getSystemService(NotificationManager::class.java)?.notify(NOTIFICATION_ID, notification)
            }
        }
    }

    private fun stopForegroundCompat() {
        if (!isForeground) return
        ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
        isForeground = false
    }
}

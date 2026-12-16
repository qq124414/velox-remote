package com.velox.remote.service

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
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import com.velox.remote.MainActivity
import com.velox.remote.R
import com.velox.remote.VeloxApplication
import java.util.Locale
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch

/**
 * Foreground service keeping active QUIC remote streaming (`mediaPlayback`) and
 * BLAKE3 file transfers (`dataSync`) alive across background transitions and PiP.
 *
 * Declared in `AndroidManifest.xml` with `android:foregroundServiceType="mediaPlayback|dataSync"`.
 */
class StreamForegroundService : Service() {

    private val serviceScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var telemetryLoopJob: Job? = null

    override fun onCreate() {
        super.onCreate()
        ensureNotificationChannel()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_DISCONNECT -> {
                val repo = (application as? VeloxApplication)?.appContainer?.repository
                serviceScope.launch {
                    repo?.disconnect()
                    stopForegroundAndSelf()
                }
                return START_NOT_STICKY
            }

            ACTION_STOP -> {
                stopForegroundAndSelf()
                return START_NOT_STICKY
            }

            else -> {
                val peerName = intent?.getStringExtra(EXTRA_PEER_NAME).orEmpty()
                val initialNotification = buildNotification(
                    peerName = peerName,
                    routeLabel = null,
                    fps = 0,
                    rttMs = 0f,
                )
                startForegroundTyped(initialNotification)
                startTelemetryUpdates(peerName)
                return START_STICKY
            }
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onDestroy() {
        telemetryLoopJob?.cancel()
        serviceScope.cancel()
        super.onDestroy()
    }

    private fun startForegroundTyped(notification: Notification) {
        val foregroundType = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK or
                ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
        } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK or
                ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
        } else {
            0
        }
        ServiceCompat.startForeground(this, NOTIFICATION_ID, notification, foregroundType)
    }

    private fun startTelemetryUpdates(initialPeerName: String) {
        telemetryLoopJob?.cancel()
        val repo = (application as? VeloxApplication)?.appContainer?.repository ?: return
        val nm = getSystemService(NotificationManager::class.java) ?: return

        telemetryLoopJob = serviceScope.launch {
            while (isActive) {
                val telemetry = repo.telemetry.value
                val peerLabel = repo.activePeerLabel.value.ifBlank { initialPeerName }
                val hasActiveTransfer = repo.fileTransfers.value.any { !it.completed && it.errorMessage == null }

                if (!telemetry.connectionState.isActiveOrConnecting && !hasActiveTransfer) {
                    stopForegroundAndSelf()
                    return@launch
                }

                val notification = buildNotification(
                    peerName = peerLabel,
                    routeLabel = telemetry.connectionState.routeType?.badgeLabel,
                    fps = telemetry.currentFps.toInt(),
                    rttMs = telemetry.networkRttMs,
                )
                nm.notify(NOTIFICATION_ID, notification)
                delay(1_000L)
            }
        }
    }

    private fun stopForegroundAndSelf() {
        telemetryLoopJob?.cancel()
        ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    private fun ensureNotificationChannel() {
        val manager = getSystemService(NotificationManager::class.java) ?: return
        if (manager.getNotificationChannel(CHANNEL_ID) != null) return
        val channel = NotificationChannel(
            CHANNEL_ID,
            getString(R.string.notification_channel_stream_name),
            NotificationManager.IMPORTANCE_LOW,
        ).apply {
            description = getString(R.string.notification_channel_stream_desc)
            setShowBadge(false)
            lockscreenVisibility = Notification.VISIBILITY_PUBLIC
        }
        manager.createNotificationChannel(channel)
    }

    private fun buildNotification(
        peerName: String,
        routeLabel: String?,
        fps: Int,
        rttMs: Float,
    ): Notification {
        val openIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val openPendingIntent = PendingIntent.getActivity(
            this,
            0,
            openIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val disconnectIntent = Intent(this, StreamForegroundService::class.java).apply {
            action = ACTION_DISCONNECT
        }
        val disconnectPendingIntent = PendingIntent.getService(
            this,
            1,
            disconnectIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val title = if (peerName.isNotBlank()) {
            "Velox · $peerName"
        } else {
            getString(R.string.notification_stream_title)
        }

        val contentText = if (routeLabel != null) {
            getString(
                R.string.notification_stream_connected,
                routeLabel,
                fps,
                String.format(Locale.US, "%.1f", rttMs),
            )
        } else {
            getString(R.string.notification_stream_connecting)
        }

        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_notification_velox)
            .setContentTitle(title)
            .setContentText(contentText)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setContentIntent(openPendingIntent)
            .addAction(
                0,
                getString(R.string.notification_stream_action_disconnect),
                disconnectPendingIntent,
            )
            .build()
    }

    companion object {
        private const val CHANNEL_ID = "velox_stream_session"
        private const val NOTIFICATION_ID = 47989

        const val ACTION_START = "com.velox.remote.action.START_STREAM_SERVICE"
        const val ACTION_STOP = "com.velox.remote.action.STOP_STREAM_SERVICE"
        const val ACTION_DISCONNECT = "com.velox.remote.action.DISCONNECT_STREAM"
        const val EXTRA_PEER_NAME = "extra_peer_name"

        fun start(context: Context, peerName: String = "") {
            val intent = Intent(context, StreamForegroundService::class.java).apply {
                action = ACTION_START
                putExtra(EXTRA_PEER_NAME, peerName)
            }
            ContextCompat.startForegroundService(context, intent)
        }

        fun stop(context: Context) {
            val intent = Intent(context, StreamForegroundService::class.java).apply {
                action = ACTION_STOP
            }
            runCatching { context.startService(intent) }
        }
    }
}

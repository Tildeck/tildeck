package com.tildeck.app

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
import android.os.PowerManager
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat

class ConnectionService : Service() {
    private lateinit var wakeLock: PowerManager.WakeLock

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        wakeLock = getSystemService(PowerManager::class.java)
            .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "tildeck:connections")
        wakeLock.acquire()
    }

    override fun onDestroy() {
        wakeLock.release()
        super.onDestroy()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent == null) {
            stopSelf()
            return START_NOT_STICKY
        }
        val type = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE
        } else {
            0
        }
        ServiceCompat.startForeground(this, NOTIFICATION_ID, notification(intent), type)
        startsPending = (startsPending - 1).coerceAtLeast(0)
        if (!wanted) hide(this)
        return START_NOT_STICKY
    }

    override fun onTaskRemoved(rootIntent: Intent?) = hide(this)

    private fun notification(intent: Intent): Notification {
        val manager = getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            manager.createNotificationChannel(
                NotificationChannel(CHANNEL_ID, intent.getStringExtra("channel"), NotificationManager.IMPORTANCE_LOW)
                    .apply { setShowBadge(false) },
            )
        }
        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_notification)
            .setContentTitle(intent.getStringExtra("title"))
            .setContentText(intent.getStringExtra("text"))
            .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
            .setContentIntent(open(this, 0, MainActivity.frontIntent(this).putExtra(MainActivity.EXTRA_OPEN, "open")))
            .addAction(0, intent.getStringExtra("disconnect"), open(this, 1, disconnectIntent()))
            .build()
    }

    private fun disconnectIntent() = Intent(this, MainActivity::class.java)
        .setAction(ACTION_DISCONNECT)
        .addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)

    companion object {
        const val ACTION_DISCONNECT = "com.tildeck.app.DISCONNECT_ALL"
        private const val CHANNEL_ID = "connections"
        private const val NOTIFICATION_ID = 1
        private const val WAITING_CHANNEL_ID = "waiting"
        private const val WAITING_NOTIFICATION_ID = 2
        private var wanted = false
        private var shown = emptyMap<String, String>()
        private var startsPending = 0

        fun show(context: Context, texts: Map<String, String>) {
            val intent = Intent(context, ConnectionService::class.java)
            texts.forEach { (key, value) -> intent.putExtra(key, value) }
            ContextCompat.startForegroundService(context, intent)
            startsPending++
            wanted = true
            shown = texts
        }

        fun showAgain(context: Context) {
            if (wanted) show(context, shown)
        }

        fun hide(context: Context) {
            wanted = false
            hideWaiting(context)
            if (startsPending == 0) context.stopService(Intent(context, ConnectionService::class.java))
        }

        fun showWaiting(context: Context, texts: Map<String, String>) {
            val manager = context.getSystemService(NotificationManager::class.java)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                manager.createNotificationChannel(
                    NotificationChannel(WAITING_CHANNEL_ID, texts["channel"], NotificationManager.IMPORTANCE_DEFAULT),
                )
            }
            val front = MainActivity.frontIntent(context).putExtra(MainActivity.EXTRA_OPEN, "waiting")
            manager.notify(
                WAITING_NOTIFICATION_ID,
                NotificationCompat.Builder(context, WAITING_CHANNEL_ID)
                    .setSmallIcon(R.drawable.ic_notification)
                    .setContentTitle(texts["title"])
                    .setContentText(texts["text"])
                    .setVisibility(NotificationCompat.VISIBILITY_PRIVATE)
                    .setAutoCancel(true)
                    .setContentIntent(open(context, 2, front))
                    .build(),
            )
        }

        fun hideWaiting(context: Context) =
            context.getSystemService(NotificationManager::class.java).cancel(WAITING_NOTIFICATION_ID)

        private fun open(context: Context, requestCode: Int, intent: Intent): PendingIntent = PendingIntent.getActivity(
            context,
            requestCode,
            intent,
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
    }
}

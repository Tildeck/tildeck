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
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat

class ConnectionService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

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
            .setContentIntent(openApp(0, null))
            .addAction(0, intent.getStringExtra("disconnect"), openApp(1, ACTION_DISCONNECT))
            .build()
    }

    private fun openApp(requestCode: Int, action: String?): PendingIntent = PendingIntent.getActivity(
        this,
        requestCode,
        if (action == null) {
            MainActivity.launchIntent(this).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        } else {
            Intent(this, MainActivity::class.java)
                .setAction(action)
                .addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        },
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
    )

    companion object {
        const val ACTION_DISCONNECT = "com.tildeck.app.DISCONNECT_ALL"
        private const val CHANNEL_ID = "connections"
        private const val NOTIFICATION_ID = 1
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
            if (startsPending == 0) context.stopService(Intent(context, ConnectionService::class.java))
        }
    }
}

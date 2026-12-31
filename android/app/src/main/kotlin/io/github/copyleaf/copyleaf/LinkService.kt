package io.github.copyleaf.copyleaf

import android.app.Notification
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.IBinder
import android.util.Log
import androidx.core.app.NotificationChannelCompat
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.app.PendingIntentCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat

/** Keeps the app connected to PCs on the network until the person disconnects. */
class LinkService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        try {
            ServiceCompat.startForeground(
                this, ID, notification(this, intent?.getStringExtra(TEXT) ?: "Connecting"),
                ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE
            )
        } catch (e: Exception) {
            // Android doesn't allow it now. The connection comes back when the app is opened.
            Log.w("Copyleaf", "background", e)
            stopSelf()
            return START_NOT_STICKY
        }
        running = true
        // Disconnected while this was still starting.
        if (!settings(this).getBoolean(KEEP, false)) {
            stopSelf()
            return START_NOT_STICKY
        }
        // After a restart of the phone, or of this service, the app itself isn't running yet.
        val app = Bridge.get(this)
        if (intent?.action == DISCONNECT) app.disconnect()
        return START_STICKY
    }

    override fun onDestroy() {
        running = false
        super.onDestroy()
    }

    /** After a restart or an update. */
    class Restart : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (intent.action != Intent.ACTION_BOOT_COMPLETED && intent.action != Intent.ACTION_MY_PACKAGE_REPLACED) return
            if (settings(context).getBoolean(KEEP, false)) start(context, null)
            Screenshots.watch(context.applicationContext)
        }
    }

    companion object {
        private const val ID = 7
        private const val CHANNEL = "link"
        private const val TEXT = "text"
        private const val KEEP = "keep"
        private const val DISCONNECT = "io.github.copyleaf.DISCONNECT"
        private var running = false
        private var shown = "Connecting"

        private fun settings(context: Context) = context.getSharedPreferences("link", Context.MODE_PRIVATE)

        fun keep(context: Context, text: String?) {
            settings(context).edit().putBoolean(KEEP, text != null).apply()
            if (text != null) shown = text
            when {
                // One that is still starting stops itself. Stopping it here would crash the app.
                text == null -> if (running) context.stopService(Intent(context, LinkService::class.java))
                running -> show(context)
                else -> start(context, text)
            }
        }

        /** Also after the person allowed notifications: Android drops the ones from before that. */
        fun show(context: Context) {
            if (running) context.getSystemService(NotificationManager::class.java).notify(ID, notification(context, shown))
        }

        private fun start(context: Context, text: String?) {
            try {
                ContextCompat.startForegroundService(context, Intent(context, LinkService::class.java).putExtra(TEXT, text))
            } catch (e: Exception) {
                Log.w("Copyleaf", "background", e)
            }
        }

        private fun notification(context: Context, text: String): Notification {
            NotificationManagerCompat.from(context).createNotificationChannel(
                NotificationChannelCompat.Builder(CHANNEL, NotificationManagerCompat.IMPORTANCE_LOW)
                    .setName("Connection to your PC").setShowBadge(false).build()
            )
            fun window(action: String?, code: Int) = PendingIntent.getActivity(
                context, code,
                Intent(context, MainActivity::class.java).setAction(action).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                PendingIntent.FLAG_IMMUTABLE
            )
            val disconnect = PendingIntentCompat.getForegroundService(
                context, 3, Intent(context, LinkService::class.java).setAction(DISCONNECT).putExtra(TEXT, "Disconnecting"),
                0, false
            )
            return NotificationCompat.Builder(context, CHANNEL)
                .setSmallIcon(R.drawable.ic_tile)
                .setContentTitle(text)
                .setContentIntent(window(Intent.ACTION_MAIN, 1))
                .addAction(0, "Save clip", window(MainActivity.ACTION_SAVE, 2))
                .addAction(0, "Disconnect", disconnect)
                .setOngoing(true)
                .setShowWhen(false)
                .setSilent(true)
                .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
                .build()
        }
    }
}

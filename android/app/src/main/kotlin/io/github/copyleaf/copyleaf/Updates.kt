package io.github.copyleaf.copyleaf

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.os.Build
import android.util.Log
import java.io.File

/**
 * Installs a new version of this app. Android itself refuses a file that isn't signed with the
 * same key. On Android 12 and newer it can go without a question.
 */
class Updates : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        when (val status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)) {
            PackageInstaller.STATUS_SUCCESS -> {}
            PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                val window = Bridge.get(context).activity
                val confirm = if (Build.VERSION.SDK_INT >= 33) {
                    intent.getParcelableExtra(Intent.EXTRA_INTENT, Intent::class.java)
                } else {
                    @Suppress("DEPRECATION")
                    intent.getParcelableExtra(Intent.EXTRA_INTENT)
                }
                // In the background, nobody expects the question. Settings still offers the update.
                if (window != null && confirm != null && !intent.getBooleanExtra(QUIET, false)) {
                    window.startActivity(confirm)
                } else {
                    val id = intent.getIntExtra(PackageInstaller.EXTRA_SESSION_ID, 0)
                    try {
                        context.packageManager.packageInstaller.abandonSession(id)
                    } catch (e: Exception) {
                        Log.w("Copyleaf", "update", e)
                    }
                }
            }
            // The person chose Cancel, or this class gave it up above.
            PackageInstaller.STATUS_FAILURE_ABORTED -> {}
            else -> {
                Log.w("Copyleaf", "update $status ${intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE)}")
                Bridge.get(context).updateFailed()
            }
        }
    }

    companion object {
        private const val QUIET = "quiet"

        fun install(context: Context, file: File, quiet: Boolean): String {
            if (Build.VERSION.SDK_INT >= 26 && !context.packageManager.canRequestPackageInstalls()) return "ask"
            // Older versions always ask, which only makes sense when the person started it.
            if (quiet && Build.VERSION.SDK_INT < 31) return "later"
            val installer = context.packageManager.packageInstaller
            val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL)
            params.setAppPackageName(context.packageName)
            params.setSize(file.length())
            if (Build.VERSION.SDK_INT >= 31) {
                params.setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED)
            }
            val id = installer.createSession(params)
            try {
                installer.openSession(id).use { session ->
                    session.openWrite("copyleaf.apk", 0, file.length()).use { out ->
                        file.inputStream().use { it.copyTo(out) }
                        session.fsync(out)
                    }
                    // Android adds the result to this intent, so it has to be mutable.
                    val flags = PendingIntent.FLAG_UPDATE_CURRENT or
                        (if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0)
                    val done = PendingIntent.getBroadcast(
                        context, id, Intent(context, Updates::class.java).putExtra(QUIET, quiet), flags
                    )
                    session.commit(done.intentSender)
                }
            } catch (e: Exception) {
                installer.abandonSession(id)
                throw e
            }
            return "started"
        }
    }
}

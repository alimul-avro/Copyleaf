package io.github.copyleaf.copyleaf

import android.annotation.SuppressLint
import android.app.job.JobInfo
import android.app.job.JobParameters
import android.app.job.JobScheduler
import android.app.job.JobService
import android.content.ComponentName
import android.content.ContentUris
import android.content.Context
import android.content.pm.PackageManager
import android.database.ContentObserver
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.util.Log

/**
 * Saves new screenshots in Copyleaf. Android wakes the app when a picture is added, so nothing
 * has to run in between.
 */
object Screenshots {
    private const val ON = "screenshots"
    private const val LAST = "last-screenshot"
    private const val JOB = 11
    private val images = MediaStore.Images.Media.EXTERNAL_CONTENT_URI
    private val handler = Handler(Looper.getMainLooper())
    private var observer: ContentObserver? = null

    val permission: String
        get() = if (Build.VERSION.SDK_INT >= 33) "android.permission.READ_MEDIA_IMAGES" else "android.permission.READ_EXTERNAL_STORAGE"

    private fun settings(context: Context) = context.getSharedPreferences("auto", Context.MODE_PRIVATE)

    fun allowed(context: Context) =
        context.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED

    fun on(context: Context) = settings(context).getBoolean(ON, false) && allowed(context)

    fun set(context: Context, on: Boolean) {
        // Only what comes from now on.
        settings(context).edit().putBoolean(ON, on).putLong(LAST, if (on) newest(context) else 0).apply()
        if (on) watch(context) else stop(context)
    }

    /** Also after a restart of the phone, which forgets the job. */
    fun watch(context: Context) {
        if (!on(context)) return
        schedule(context)
        if (observer != null) return
        // Faster than the job, while the app runs anyway.
        val o = object : ContentObserver(handler) {
            private val look = Runnable { scan(context) {} }
            override fun onChange(selfChange: Boolean) {
                handler.removeCallbacks(look)
                handler.postDelayed(look, 400)
            }
        }
        context.contentResolver.registerContentObserver(images, true, o)
        observer = o
    }

    private fun stop(context: Context) {
        context.getSystemService(JobScheduler::class.java).cancel(JOB)
        observer?.let { context.contentResolver.unregisterContentObserver(it) }
        observer = null
    }

    fun schedule(context: Context) {
        val job = JobInfo.Builder(JOB, ComponentName(context, ScreenshotJob::class.java))
            .addTriggerContentUri(JobInfo.TriggerContentUri(images, JobInfo.TriggerContentUri.FLAG_NOTIFY_FOR_DESCENDANTS))
            .setTriggerContentUpdateDelay(500)
            .setTriggerContentMaxDelay(2000)
            .build()
        context.getSystemService(JobScheduler::class.java).schedule(job)
    }

    private fun newest(context: Context): Long = try {
        context.contentResolver.query(images, arrayOf(MediaStore.Images.Media._ID), null, null, null)?.use { c ->
            var max = 0L
            while (c.moveToNext()) max = maxOf(max, c.getLong(0))
            max
        } ?: 0
    } catch (e: Exception) {
        0
    }

    /** Sends the new screenshots to the app, and calls [done] when they are saved. */
    @SuppressLint("InlinedApi")
    fun scan(context: Context, done: () -> Unit) {
        if (!on(context)) return done()
        val last = settings(context).getLong(LAST, 0)
        val found = ArrayList<Long>()
        try {
            val place = if (Build.VERSION.SDK_INT >= 29) MediaStore.Images.Media.RELATIVE_PATH else "_data"
            val since = System.currentTimeMillis() / 1000 - 300
            context.contentResolver.query(
                images, arrayOf(MediaStore.Images.Media._ID, place, MediaStore.Images.Media.DISPLAY_NAME),
                "_id>? AND date_added>?", arrayOf("$last", "$since"), "_id"
            )?.use { c ->
                while (c.moveToNext()) {
                    if ("${c.getString(1)}/${c.getString(2)}".contains("screenshot", ignoreCase = true)) found += c.getLong(0)
                }
            }
        } catch (e: Exception) {
            Log.w("Copyleaf", "screenshots", e)
        }
        if (found.isEmpty()) return done()
        settings(context).edit().putLong(LAST, found.last()).apply()
        val bridge = Bridge.get(context)
        var left = found.size
        for (id in found) {
            bridge.deliver(mapOf("screenshot" to ContentUris.withAppendedId(images, id))) { if (--left == 0) done() }
        }
    }
}

class ScreenshotJob : JobService() {
    override fun onStartJob(params: JobParameters): Boolean {
        var open = true
        val end = {
            if (open) {
                open = false
                // Each job sees one change.
                if (Screenshots.on(this)) Screenshots.schedule(this)
                jobFinished(params, false)
            }
        }
        Screenshots.scan(applicationContext, end)
        Handler(Looper.getMainLooper()).postDelayed(end, 30_000)
        return true
    }

    override fun onStopJob(params: JobParameters) = false
}

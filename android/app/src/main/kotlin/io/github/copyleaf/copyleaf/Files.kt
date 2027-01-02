package io.github.copyleaf.copyleaf

import android.Manifest
import android.app.Activity
import android.app.ActivityManager
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.media.MediaMetadataRetriever
import android.media.MediaScannerConnection
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.BatteryManager
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.StatFs
import android.os.storage.StorageManager
import android.provider.Settings
import android.webkit.MimeTypeMap
import androidx.core.content.FileProvider
import io.flutter.plugin.common.BasicMessageChannel
import io.flutter.plugin.common.BinaryCodec
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.ByteBuffer
import java.security.MessageDigest
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/** What the file manager needs from Android. Everything else about files is in the Dart part. */
object Files {
    const val ASK_FILES = 45

    /** Returns false for a call that isn't about files. */
    fun handle(context: Context, window: () -> Activity, call: MethodCall, result: MethodChannel.Result): Boolean {
        when (call.method) {
            "filesAllowed" -> result.success(allowed(context))
            "askFiles" -> {
                ask(window())
                result.success(null)
            }
            "volumes" -> result.success(volumes(context))
            "space" -> result.success(space(call.arguments as String))
            "openFile" -> result.success(open(window(), File(call.arguments as String)))
            "videoThumb" -> videoThumb(call.argument("path")!!, call.argument("size")!!, result)
            "scan" -> {
                MediaScannerConnection.scanFile(context, call.arguments<List<String>>()!!.toTypedArray(), null, null)
                result.success(null)
            }
            "condition" -> result.success(condition(context))
            "hold" -> {
                hold(context, call.arguments as Boolean)
                result.success(null)
            }
            else -> return false
        }
        return true
    }

    private val oldPermissions = arrayOf(Manifest.permission.READ_EXTERNAL_STORAGE, Manifest.permission.WRITE_EXTERNAL_STORAGE)

    private fun allowed(context: Context) =
        if (Build.VERSION.SDK_INT >= 30) {
            Environment.isExternalStorageManager()
        } else {
            oldPermissions.all { context.checkSelfPermission(it) == PackageManager.PERMISSION_GRANTED }
        }

    private fun ask(window: Activity) {
        if (Build.VERSION.SDK_INT < 30) return window.requestPermissions(oldPermissions, ASK_FILES)
        try {
            window.startActivity(
                Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION, Uri.parse("package:${window.packageName}"))
            )
        } catch (e: ActivityNotFoundException) {
            window.startActivity(Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION))
        }
    }

    /** The phone's own storage and its cards, each with a path and a name. */
    private fun volumes(context: Context): List<Map<String, String>> {
        val own = Environment.getExternalStorageDirectory().path
        if (Build.VERSION.SDK_INT < 30) return listOf(mapOf("path" to own, "name" to ""))
        return context.getSystemService(StorageManager::class.java).storageVolumes
            .filter { it.state == Environment.MEDIA_MOUNTED }
            .mapNotNull { v ->
                v.directory?.let { mapOf("path" to it.path, "name" to if (v.isPrimary) "" else v.getDescription(context)) }
            }
    }

    private fun space(path: String): List<Long>? =
        try {
            StatFs(path).let { listOf(it.availableBytes, it.totalBytes) }
        } catch (e: IllegalArgumentException) {
            null
        }

    private fun open(window: Activity, file: File): Boolean {
        val uri = FileProvider.getUriForFile(window, "${window.packageName}.files", file)
        val type = MimeTypeMap.getSingleton().getMimeTypeFromExtension(file.extension.lowercase()) ?: "*/*"
        val view = Intent(Intent.ACTION_VIEW).setDataAndType(uri, type).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        return try {
            window.startActivity(Intent.createChooser(view, null))
            true
        } catch (e: ActivityNotFoundException) {
            false
        }
    }

    private fun videoThumb(path: String, size: Int, result: MethodChannel.Result) {
        val main = Handler(Looper.getMainLooper())
        Thread {
            val png = try {
                val reader = MediaMetadataRetriever()
                try {
                    reader.setDataSource(path)
                    reader.getFrameAtTime(1_000_000)?.let { frame ->
                        val scale = size.toFloat() / maxOf(frame.width, frame.height)
                        val small = Bitmap.createScaledBitmap(
                            frame, maxOf(1, (frame.width * scale).toInt()), maxOf(1, (frame.height * scale).toInt()), true
                        )
                        ByteArrayOutputStream().also { small.compress(Bitmap.CompressFormat.JPEG, 80, it) }.toByteArray()
                    }
                } finally {
                    reader.release()
                }
            } catch (e: Exception) {
                null
            }
            main.post { result.success(png) }
        }.start()
    }

    /** The same answers as WindowsInfo.condition in the Dart part. */
    private fun condition(context: Context): Map<String, Any?> {
        val battery = context.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED))
        val level = battery?.getIntExtra(BatteryManager.EXTRA_LEVEL, -1) ?: -1
        val scale = battery?.getIntExtra(BatteryManager.EXTRA_SCALE, 100) ?: 100
        val power = context.getSystemService(PowerManager::class.java)
        val memory = ActivityManager.MemoryInfo()
        context.getSystemService(ActivityManager::class.java).getMemoryInfo(memory)
        return mapOf(
            "battery" to if (level < 0) null else level * 100 / scale,
            "charging" to ((battery?.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0) ?: 0) != 0),
            "saver" to power.isPowerSaveMode,
            // Android keeps little memory free on purpose, so only its own warning counts.
            "memoryFree" to if (memory.lowMemory) 0.0 else 0.5,
            "memory" to memory.totalMem,
            "busy" to 0.0,
            "hot" to (Build.VERSION.SDK_INT >= 29 && power.currentThermalStatus >= PowerManager.THERMAL_STATUS_MODERATE),
            "cores" to Runtime.getRuntime().availableProcessors(),
        )
    }

    private var awake: PowerManager.WakeLock? = null
    private var wifi: WifiManager.WifiLock? = null

    /** Keeps the phone and its Wi-Fi awake, only while files travel. */
    @Suppress("DEPRECATION")
    private fun hold(context: Context, on: Boolean) {
        if (on) {
            val lock = awake ?: context.getSystemService(PowerManager::class.java)
                .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "copyleaf:files").apply { setReferenceCounted(false) }.also { awake = it }
            lock.acquire(6 * 60 * 60 * 1000L)
            val radio = wifi ?: (context.applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager)
                .createWifiLock(WifiManager.WIFI_MODE_FULL_HIGH_PERF, "copyleaf:files").apply { setReferenceCounted(false) }.also { wifi = it }
            radio.acquire()
        } else {
            awake?.takeIf { it.isHeld }?.release()
            wifi?.takeIf { it.isHeld }?.release()
        }
    }

    // Encryption and hashes, on threads in the background. See fast.dart.

    fun serve(messenger: BinaryMessenger) {
        val queue = messenger.makeBackgroundTaskQueue(BinaryMessenger.TaskQueueOptions().setIsSerial(false))
        BasicMessageChannel(messenger, "copyleaf/fast", BinaryCodec.INSTANCE, queue).setMessageHandler { message, reply ->
            reply.reply(
                try {
                    work(message!!)
                } catch (e: Exception) {
                    ByteBuffer.allocateDirect(1).put(0)
                }
            )
        }
    }

    private fun work(message: ByteBuffer): ByteBuffer {
        message.rewind()
        val job = message.get().toInt()
        val key = ByteArray(32).also { message.get(it) }
        val number = ByteArray(12).also { message.get(it) }
        val data = ByteArray(message.remaining()).also { message.get(it) }
        val out = if (job == 2) {
            MessageDigest.getInstance("SHA-256").digest(data)
        } else {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(if (job == 0) Cipher.ENCRYPT_MODE else Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, number))
            cipher.doFinal(data)
        }
        return ByteBuffer.allocateDirect(out.size + 1).put(1).put(out)
    }
}

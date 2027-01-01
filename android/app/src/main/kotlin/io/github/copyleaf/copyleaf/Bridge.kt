package io.github.copyleaf.copyleaf

import android.annotation.SuppressLint
import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.AudioAttributes
import android.media.MediaPlayer
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.OpenableColumns
import android.provider.Settings
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.speech.tts.TextToSpeech
import androidx.core.content.FileProvider
import com.google.mlkit.vision.common.InputImage
import com.google.mlkit.vision.text.TextRecognition
import com.google.mlkit.vision.text.latin.TextRecognizerOptions
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Connects the app to Android: clipboard, share menu, quick tile, key storage and the connection
 * in the background. It lives as long as the process, because the connection to a PC goes on
 * after the window is closed.
 */
class Bridge private constructor(private val context: Context) {
    val engine = FlutterEngine(context)
    private val channel = MethodChannel(engine.dartExecutor.binaryMessenger, "copyleaf/native")

    private val handler = Handler(Looper.getMainLooper())

    /** The window, while there is one. */
    var activity: Activity? = null
    private var speech: TextToSpeech? = null

    /** What another app sent before the Dart side was ready to take it. */
    private val pending = ArrayDeque<Pair<Map<String, Any>, () -> Unit>>()

    /** Whether the window is in front, where the clipboard can be read directly. */
    var inFront = false
    private var dartReady = false

    init {
        channel.setMethodCallHandler { call, result ->
            try {
                handle(call, result)
            } catch (e: Exception) {
                result.error("native", e.message, null)
            }
        }
        engine.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint.createDefault())
    }

    fun updateFailed() = channel.invokeMethod("updateFailed", null)

    fun disconnect() = channel.invokeMethod("disconnect", null)

    // The connection in the background

    private var watching = false
    private val networks = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) {
            handler.post { channel.invokeMethod("network", null) }
        }
    }

    private fun keepRunning(text: String?) {
        LinkService.keep(context, text)
        val manager = context.getSystemService(ConnectivityManager::class.java)
        if (text != null && !watching) {
            manager.registerNetworkCallback(
                NetworkRequest.Builder().addTransportType(NetworkCapabilities.TRANSPORT_WIFI).build(), networks
            )
            watching = true
        } else if (text == null && watching) {
            manager.unregisterNetworkCallback(networks)
            watching = false
        }
    }

    private fun batterySaved() =
        !context.getSystemService(PowerManager::class.java).isIgnoringBatteryOptimizations(context.packageName)

    @SuppressLint("BatteryLife")
    private fun askBattery() {
        val ask = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, Uri.parse("package:${context.packageName}"))
        try {
            window().startActivity(ask)
        } catch (e: ActivityNotFoundException) {
            window().startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
        }
    }

    private fun askNotifications() {
        val permission = "android.permission.POST_NOTIFICATIONS"
        if (Build.VERSION.SDK_INT >= 33 && context.checkSelfPermission(permission) != PackageManager.PERMISSION_GRANTED) {
            activity?.requestPermissions(arrayOf(permission), ASK_NOTIFICATIONS)
        }
    }

    private fun window(): Activity = activity ?: throw IllegalStateException("Open Copyleaf first.")

    /** Clips sent through the share menu, the text selection menu or the quick tile. */
    fun receive(intent: Intent?) {
        val message: Map<String, Any> = when (intent?.action) {
            Intent.ACTION_SEND -> {
                val image = if (intent.type?.startsWith("image/") == true) stream(intent) else null
                val text = intent.getStringExtra(Intent.EXTRA_TEXT)
                when {
                    image != null -> mapOf("image" to image)
                    text != null -> mapOf("text" to text)
                    else -> return
                }
            }
            Intent.ACTION_PROCESS_TEXT -> {
                val text = intent.getCharSequenceExtra(Intent.EXTRA_PROCESS_TEXT) ?: return
                mapOf("text" to text.toString())
            }
            MainActivity.ACTION_SAVE -> mapOf("save" to true)
            else -> return
        }
        val translate = intent.component?.className?.endsWith(".Translate") == true
        deliver(if (translate) message + ("translate" to true) else message) {}
    }

    /** Hands something to the Dart side, now or when it is ready. [done] is called when it is saved. */
    fun deliver(message: Map<String, Any>, done: () -> Unit) {
        if (!dartReady) {
            pending += message to done
            return
        }
        // Pictures are slow to read.
        Thread {
            val content = resolve(message)
            handler.post {
                channel.invokeMethod("received", content, object : MethodChannel.Result {
                    override fun success(result: Any?) = done()
                    override fun error(code: String, message: String?, details: Any?) = done()
                    override fun notImplemented() = done()
                })
            }
        }.start()
    }

    private fun stream(intent: Intent): Uri? =
        if (Build.VERSION.SDK_INT >= 33) {
            intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
        } else {
            @Suppress("DEPRECATION")
            intent.getParcelableExtra(Intent.EXTRA_STREAM)
        }

    private fun resolve(message: Map<String, Any>): Map<String, Any?> =
        message.mapValues { (_, v) -> if (v is Uri) readImage(v) else v }

    /** Any picture as PNG, scaled down when it would not fit in memory. */
    private fun readImage(uri: Uri): ByteArray? {
        // Another app must not trick this one into sharing its own files.
        if (uri.scheme != "content" || uri.authority == "${context.packageName}.files") return null
        return try {
            // Most screenshots are PNG files already.
            if (context.contentResolver.getType(uri) == "image/png") {
                val bytes = context.contentResolver.openInputStream(uri)?.use { it.readBytes() }
                if (bytes != null && bytes.size < 12_000_000) return bytes
            }
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            context.contentResolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, bounds) }
            if (bounds.outWidth <= 0) return null
            var sample = 1
            while (bounds.outWidth.toLong() * bounds.outHeight / (sample * sample) > 24_000_000) sample *= 2
            val options = BitmapFactory.Options().apply { inSampleSize = sample }
            val bitmap = context.contentResolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, options) }
            bitmap?.let { b ->
                ByteArrayOutputStream().also { b.compress(Bitmap.CompressFormat.PNG, 100, it) }.toByteArray()
            }
        } catch (e: Exception) {
            null
        }
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "ready" -> {
                dartReady = true
                result.success(null)
                while (pending.isNotEmpty()) pending.removeFirst().let { (message, done) -> deliver(message, done) }
                Screenshots.watch(context)
            }
            "readClipboard" -> result.success(readClipboard())
            "writeClipboard" -> result.success(writeClipboard(call.arguments()!!))
            "wrapKey" -> result.success(crypt(Cipher.ENCRYPT_MODE, call.arguments()!!))
            "unwrapKey" -> result.success(crypt(Cipher.DECRYPT_MODE, call.arguments()!!))
            "speak" -> {
                speak(call.arguments()!!)
                result.success(null)
            }
            "stopSpeaking" -> {
                speech?.stop()
                result.success(null)
            }
            "share" -> {
                share(call.argument("text"), call.argument("png"))
                result.success(null)
            }
            "playSound" -> {
                playSound(call.argument("asset"), call.argument("path"))
                result.success(null)
            }
            "pickSound" -> {
                window()
                picking?.success(null)
                picking = result
                val open = Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("audio/*")
                @Suppress("DEPRECATION")
                window().startActivityForResult(open, PICK_SOUND)
            }
            "saveDocument" -> {
                window()
                saving?.success(false)
                saving = result
                toSave = call.argument("data")
                val create = Intent(Intent.ACTION_CREATE_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE)
                    .setType(call.argument("mime")).putExtra(Intent.EXTRA_TITLE, call.argument<String>("name"))
                @Suppress("DEPRECATION")
                window().startActivityForResult(create, SAVE_FILE)
            }
            "keepRunning" -> {
                keepRunning(call.arguments as String?)
                result.success(null)
            }
            "askNotifications" -> {
                askNotifications()
                result.success(null)
            }
            "applyUpdate" -> result.success(
                Updates.install(context, File(call.argument<String>("path")!!), call.argument<Boolean>("quiet") == true)
            )
            "allowUpdates" -> {
                window().startActivity(
                    Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:${context.packageName}"))
                )
                result.success(null)
            }
            "unmetered" -> result.success(
                !context.getSystemService(ConnectivityManager::class.java).isActiveNetworkMetered
            )
            "recognizeText" -> recognize(call.arguments()!!, result)
            "copyWatch" -> result.success(CopyWatch.on(context))
            "setCopyWatch" -> {
                if (call.arguments as Boolean) {
                    window().startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS))
                } else {
                    CopyWatch.stop()
                }
                result.success(null)
            }
            "screenshots" -> result.success(Screenshots.on(context))
            "setScreenshots" -> {
                if (call.arguments as Boolean && !Screenshots.allowed(context)) {
                    asking?.success(false)
                    asking = result
                    window().requestPermissions(arrayOf(Screenshots.permission), ASK_PICTURES)
                } else {
                    Screenshots.set(context, call.arguments as Boolean)
                    result.success(Screenshots.on(context))
                }
            }
            "batterySaved" -> result.success(batterySaved())
            "askBattery" -> {
                askBattery()
                result.success(null)
            }
            "deviceName" -> result.success(Build.MODEL)
            else -> result.notImplemented()
        }
    }

    private val clipboard get() = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager

    fun readClipboard(): Map<String, ByteArray> {
        val out = HashMap<String, ByteArray>()
        val clip = clipboard.primaryClip ?: return out
        if (clip.itemCount == 0) return out
        val extras = clip.description.extras
        if (extras?.getBoolean("android.content.extra.IS_SENSITIVE") == true) return out
        val item = clip.getItemAt(0)
        item.uri?.takeIf { context.contentResolver.getType(it)?.startsWith("image/") == true }?.let { uri ->
            readImage(uri)?.let { out["png"] = it }
        }
        if (out.isEmpty()) {
            val text = (0 until clip.itemCount).mapNotNull { clip.getItemAt(it).text?.toString() }
                .joinToString("\n")
            if (text.isNotEmpty()) out["text"] = text.toByteArray()
            item.htmlText?.takeIf { it.isNotEmpty() }?.let { out["html"] = it.toByteArray() }
        }
        return out
    }

    private fun writeClipboard(formats: Map<String, ByteArray>): Boolean {
        val png = formats["png"]
        val text = formats["text"]?.decodeToString()
        val html = formats["html"]?.decodeToString()
        val clip = when {
            text == null && png != null -> ClipData.newUri(context.contentResolver, "Copyleaf", imageUri(png))
            html != null -> ClipData.newHtmlText("Copyleaf", text ?: "", html)
            text != null -> ClipData.newPlainText("Copyleaf", text)
            else -> return false
        }
        clipboard.setPrimaryClip(clip)
        CopyWatch.ownCopy()
        return true
    }

    private fun imageUri(png: ByteArray): Uri {
        val dir = File(context.cacheDir, "shared").apply { mkdirs() }
        dir.listFiles()?.forEach { it.delete() }
        val file = File(dir, "clip-${System.currentTimeMillis()}.png").apply { writeBytes(png) }
        return FileProvider.getUriForFile(context, "${context.packageName}.files", file)
    }

    private fun share(text: String?, png: ByteArray?) {
        val send = Intent(Intent.ACTION_SEND)
        if (png != null) {
            val uri = imageUri(png)
            send.setType("image/png").putExtra(Intent.EXTRA_STREAM, uri)
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            send.clipData = ClipData(ClipDescription("clip", arrayOf("image/png")), ClipData.Item(uri))
        } else {
            send.setType("text/plain").putExtra(Intent.EXTRA_TEXT, text)
        }
        window().startActivity(Intent.createChooser(send, null))
    }

    private fun speak(text: String) {
        val say = { t: TextToSpeech ->
            t.stop()
            text.chunked(TextToSpeech.getMaxSpeechInputLength() - 1).forEach {
                t.speak(it, TextToSpeech.QUEUE_ADD, null, "clip")
            }
        }
        val ready = speech
        if (ready != null) {
            say(ready)
        } else {
            speech = TextToSpeech(context) { status -> if (status == TextToSpeech.SUCCESS) speech?.let(say) }
        }
    }

    private var player: MediaPlayer? = null
    private var picking: MethodChannel.Result? = null

    private val endSound = Runnable { stopSound() }

    private fun stopSound() {
        handler.removeCallbacks(endSound)
        player?.release()
        player = null
    }

    /** Follows the system volume, so it is silent when the phone is. */
    private fun playSound(asset: String?, path: String?) {
        stopSound()
        val p = MediaPlayer()
        player = p
        p.setAudioAttributes(
            AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_ASSISTANCE_SONIFICATION)
                .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION).build()
        )
        if (asset != null) {
            val key = FlutterInjector.instance().flutterLoader().getLookupKeyForAsset(asset)
            context.assets.openFd(key).use { p.setDataSource(it.fileDescriptor, it.startOffset, it.length) }
        } else {
            p.setDataSource(path!!)
        }
        p.setOnPreparedListener {
            it.start()
            handler.postDelayed(endSound, SOUND_LIMIT)
        }
        p.setOnCompletionListener { stopSound() }
        p.setOnErrorListener { _, _, _ ->
            stopSound()
            true
        }
        p.prepareAsync()
    }

    private var asking: MethodChannel.Result? = null

    fun picturesAnswered() {
        val result = asking ?: return
        asking = null
        if (Screenshots.allowed(context)) Screenshots.set(context, true)
        result.success(Screenshots.on(context))
    }

    private fun recognize(png: ByteArray, result: MethodChannel.Result) {
        val bitmap = BitmapFactory.decodeByteArray(png, 0, png.size)
            ?: return result.error("ocr", "The text in this picture can't be read.", null)
        val reader = TextRecognition.getClient(TextRecognizerOptions.DEFAULT_OPTIONS)
        reader.process(InputImage.fromBitmap(bitmap, 0)).addOnSuccessListener { found ->
            if (found.text.isBlank()) {
                result.error("ocr", "There is no readable text in this picture.", null)
            } else {
                result.success(found.text)
            }
        }.addOnFailureListener {
            result.error("ocr", "The text in this picture can't be read.", null)
        }.addOnCompleteListener { reader.close() }
    }

    private var saving: MethodChannel.Result? = null
    private var toSave: ByteArray? = null

    fun placePicked(resultCode: Int, data: Intent?) {
        val result = saving ?: return
        val bytes = toSave
        saving = null
        toSave = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null || bytes == null) return result.success(false)
        try {
            context.contentResolver.openOutputStream(uri, "wt")!!.use { it.write(bytes) }
            result.success(true)
        } catch (e: Exception) {
            result.error("save", "The file can't be saved there.", null)
        }
    }

    fun soundPicked(resultCode: Int, data: Intent?) {
        val result = picking ?: return
        picking = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) return result.success(null)
        try {
            val name = context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
                ?.use { if (it.moveToFirst()) it.getString(0) else null } ?: "Sound"
            val file = File(context.cacheDir, "picked-sound")
            context.contentResolver.openInputStream(uri)!!.use { from ->
                file.outputStream().use { to ->
                    // Stop just above the limit, which the Dart side then reports.
                    val buffer = ByteArray(65536)
                    var total = 0
                    while (total <= MAX_SOUND) {
                        val n = from.read(buffer)
                        if (n < 0) break
                        to.write(buffer, 0, n)
                        total += n
                    }
                }
            }
            result.success(mapOf("path" to file.path, "name" to name))
        } catch (e: Exception) {
            result.error("sound", "This file can't be opened.", null)
        }
    }

    /** A key that never leaves the phone's secure storage. */
    private fun deviceKey(): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (store.getKey(KEY_NAME, null) as? SecretKey)?.let { return it }
        val spec = KeyGenParameterSpec.Builder(
            KEY_NAME, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
        ).setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256).build()
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
            .apply { init(spec) }.generateKey()
    }

    private fun crypt(mode: Int, data: ByteArray): ByteArray {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        return if (mode == Cipher.ENCRYPT_MODE) {
            cipher.init(mode, deviceKey())
            cipher.iv + cipher.doFinal(data)
        } else {
            cipher.init(mode, deviceKey(), GCMParameterSpec(128, data, 0, 12))
            cipher.doFinal(data, 12, data.size - 12)
        }
    }

    companion object {
        const val PICK_SOUND = 41
        const val SAVE_FILE = 43
        const val ASK_PICTURES = 44
        const val ASK_NOTIFICATIONS = 42
        private const val SOUND_LIMIT = 4000L
        private const val MAX_SOUND = 5 * 1024 * 1024
        private const val KEY_NAME = "copyleaf-storage"

        @SuppressLint("StaticFieldLeak") // It holds the application, not a window.
        private var one: Bridge? = null

        /** Starts the app without a window when it isn't running yet. */
        fun get(context: Context): Bridge = one ?: Bridge(context.applicationContext).also { one = it }
    }
}

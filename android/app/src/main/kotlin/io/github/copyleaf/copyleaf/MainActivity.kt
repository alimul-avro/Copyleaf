package io.github.copyleaf.copyleaf

import android.content.ClipData
import android.content.ClipDescription
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.AudioAttributes
import android.media.MediaPlayer
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.speech.tts.TextToSpeech
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** Connects the app to Android: clipboard, share menu, quick tile and key storage. */
class MainActivity : FlutterActivity() {
    private var channel: MethodChannel? = null
    private var speech: TextToSpeech? = null

    /** What another app sent before the Dart side was ready to take it. */
    private var pending: Map<String, Any>? = null
    private var dartReady = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "copyleaf/native").also {
            it.setMethodCallHandler { call, result ->
                try {
                    handle(call, result)
                } catch (e: Exception) {
                    result.error("native", e.message, null)
                }
            }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // A restored activity still holds the old intent, which was handled already.
        if (savedInstanceState == null) receive(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        receive(intent)
    }

    override fun onDestroy() {
        stopSound()
        speech?.shutdown()
        super.onDestroy()
    }

    /** Clips sent through the share menu, the text selection menu or the quick tile. */
    private fun receive(intent: Intent?) {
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
            ACTION_SAVE -> mapOf("save" to true)
            else -> return
        }
        if (dartReady) channel?.invokeMethod("received", resolve(message)) else pending = message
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
        if (uri.scheme != "content" || uri.authority == "$packageName.files") return null
        return try {
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            contentResolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, bounds) }
            if (bounds.outWidth <= 0) return null
            var sample = 1
            while (bounds.outWidth.toLong() * bounds.outHeight / (sample * sample) > 24_000_000) sample *= 2
            val options = BitmapFactory.Options().apply { inSampleSize = sample }
            val bitmap = contentResolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, options) }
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
                result.success(pending?.let { resolve(it) })
                pending = null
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
                picking?.success(null)
                picking = result
                val open = Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("audio/*")
                @Suppress("DEPRECATION")
                startActivityForResult(open, PICK_SOUND)
            }
            "deviceName" -> result.success(Build.MODEL)
            else -> result.notImplemented()
        }
    }

    private val clipboard get() = getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager

    private fun readClipboard(): Map<String, ByteArray> {
        val out = HashMap<String, ByteArray>()
        val clip = clipboard.primaryClip ?: return out
        if (clip.itemCount == 0) return out
        val extras = clip.description.extras
        if (extras?.getBoolean("android.content.extra.IS_SENSITIVE") == true) return out
        val item = clip.getItemAt(0)
        item.uri?.takeIf { contentResolver.getType(it)?.startsWith("image/") == true }?.let { uri ->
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
            text == null && png != null -> ClipData.newUri(contentResolver, "Copyleaf", imageUri(png))
            html != null -> ClipData.newHtmlText("Copyleaf", text ?: "", html)
            text != null -> ClipData.newPlainText("Copyleaf", text)
            else -> return false
        }
        clipboard.setPrimaryClip(clip)
        return true
    }

    private fun imageUri(png: ByteArray): Uri {
        val dir = File(cacheDir, "shared").apply { mkdirs() }
        dir.listFiles()?.forEach { it.delete() }
        val file = File(dir, "clip-${System.currentTimeMillis()}.png").apply { writeBytes(png) }
        return FileProvider.getUriForFile(this, "$packageName.files", file)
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
        startActivity(Intent.createChooser(send, null))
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
            speech = TextToSpeech(this) { status -> if (status == TextToSpeech.SUCCESS) speech?.let(say) }
        }
    }

    private var player: MediaPlayer? = null
    private var picking: MethodChannel.Result? = null
    private val handler = Handler(Looper.getMainLooper())

    private fun stopSound() {
        handler.removeCallbacksAndMessages(null)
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
            assets.openFd(key).use { p.setDataSource(it.fileDescriptor, it.startOffset, it.length) }
        } else {
            p.setDataSource(path!!)
        }
        p.setOnPreparedListener {
            it.start()
            handler.postDelayed({ stopSound() }, SOUND_LIMIT)
        }
        p.setOnCompletionListener { stopSound() }
        p.setOnErrorListener { _, _, _ ->
            stopSound()
            true
        }
        p.prepareAsync()
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode != PICK_SOUND) {
            @Suppress("DEPRECATION")
            return super.onActivityResult(requestCode, resultCode, data)
        }
        val result = picking ?: return
        picking = null
        val uri = data?.data
        if (resultCode != RESULT_OK || uri == null) return result.success(null)
        try {
            val name = contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
                ?.use { if (it.moveToFirst()) it.getString(0) else null } ?: "Sound"
            val file = File(cacheDir, "picked-sound")
            contentResolver.openInputStream(uri)!!.use { from ->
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
        const val ACTION_SAVE = "io.github.copyleaf.SAVE_CLIPBOARD"
        private const val PICK_SOUND = 41
        private const val SOUND_LIMIT = 4000L
        private const val MAX_SOUND = 5 * 1024 * 1024
        private const val KEY_NAME = "copyleaf-storage"
    }
}

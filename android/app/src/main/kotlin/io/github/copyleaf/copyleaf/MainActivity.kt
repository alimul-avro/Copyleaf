package io.github.copyleaf.copyleaf

import android.content.Context
import android.content.Intent
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

/** The window. The app itself lives in [Bridge], and goes on when this is closed. */
class MainActivity : FlutterActivity() {
    override fun provideFlutterEngine(context: Context): FlutterEngine = Bridge.get(context).engine

    override fun shouldDestroyEngineWithHost() = false

    override fun onCreate(savedInstanceState: Bundle?) {
        Bridge.get(this).activity = this
        super.onCreate(savedInstanceState)
        // A restored activity still holds the old intent, which was handled already.
        if (savedInstanceState == null) Bridge.get(this).receive(intent)
    }

    override fun onResume() {
        super.onResume()
        Bridge.get(this).inFront = true
    }

    override fun onPause() {
        Bridge.get(this).inFront = false
        super.onPause()
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, results: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, results)
        if (requestCode == Bridge.ASK_PICTURES) Bridge.get(this).picturesAnswered()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        Bridge.get(this).receive(intent)
    }

    override fun onDestroy() {
        val bridge = Bridge.get(this)
        if (bridge.activity === this) bridge.activity = null
        super.onDestroy()
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == Bridge.PICK_SOUND) return Bridge.get(this).soundPicked(resultCode, data)
        if (requestCode == Bridge.SAVE_FILE) return Bridge.get(this).placePicked(resultCode, data)
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == Bridge.ASK_NOTIFICATIONS) LinkService.show(this)
    }

    companion object {
        const val ACTION_SAVE = "io.github.copyleaf.SAVE_CLIPBOARD"
    }
}

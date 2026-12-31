package io.github.copyleaf.copyleaf

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.AccessibilityServiceInfo
import android.annotation.SuppressLint
import android.content.ClipboardManager
import android.content.Context
import android.graphics.PixelFormat
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.View
import android.view.WindowManager
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityManager

/**
 * Notices that the person copied something in another app. Android gives the clipboard only to the
 * window that has the focus, so an invisible one takes it for a moment. This service can't read
 * the screen: it only hears which buttons are pressed, and looks for "Copy" and "Cut".
 */
class CopyWatch : AccessibilityService() {
    private val handler = Handler(Looper.getMainLooper())
    private val take = Runnable { take() }
    private var window: View? = null

    private val words by lazy {
        listOf("copy", "cut", "copied", getString(android.R.string.copy), getString(android.R.string.cut)).map { it.lowercase() }
    }

    override fun onServiceConnected() {
        one = this
        seen = stamp()
        // Starts the app, so that the first copy is quick too.
        Bridge.get(this)
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent) {
        if (event.packageName == packageName) return
        val type = event.eventType
        val hit = if (event.packageName == "com.android.systemui" && type != AccessibilityEvent.TYPE_VIEW_CLICKED) {
            // The small preview that Android 13 and newer show after a copy.
            "${event.className} ${event.text}".contains("clipboard", ignoreCase = true)
        } else if (type == AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED) {
            false
        } else {
            // Notifications have this type too. Only the short notes such as "Copied" count.
            if (type == AccessibilityEvent.TYPE_NOTIFICATION_STATE_CHANGED && event.className?.contains("Toast") != true) return
            val said = (event.text.joinToString(" ") + " " + (event.contentDescription ?: "")).lowercase()
            said.length < 80 && words.any { said.contains(it) }
        }
        if (!hit) return
        // Most apps copy right after the press.
        handler.removeCallbacks(take)
        handler.postDelayed(take, 250)
    }

    private fun stamp(): Long {
        if (Build.VERSION.SDK_INT < 26) return -1
        // Null without the focus, in which case the window below finds out.
        return getSystemService(ClipboardManager::class.java).primaryClipDescription?.timestamp ?: -1
    }

    @SuppressLint("ViewConstructor")
    private inner class Grab(context: Context) : View(context) {
        override fun onWindowFocusChanged(hasFocus: Boolean) {
            super.onWindowFocusChanged(hasFocus)
            if (!hasFocus || window !== this) return
            try {
                val now = stamp()
                if (now == -1L || now != seen) {
                    seen = now
                    val formats = Bridge.get(context).readClipboard()
                    if (formats.isNotEmpty()) Bridge.get(context).deliver(mapOf("copied" to formats)) {}
                }
            } catch (e: Exception) {
                Log.w("Copyleaf", "copy", e)
            }
            handler.post { drop() }
        }
    }

    private fun take() {
        // The app's own window reads the clipboard itself.
        if (window != null || Bridge.get(this).inFront) return
        val view = Grab(this)
        val at = WindowManager.LayoutParams(
            1, 1, WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE or
                WindowManager.LayoutParams.FLAG_ALT_FOCUSABLE_IM,
            PixelFormat.TRANSLUCENT
        )
        window = view
        try {
            getSystemService(WindowManager::class.java).addView(view, at)
        } catch (e: Exception) {
            window = null
            Log.w("Copyleaf", "copy", e)
            return
        }
        // Never keep the focus from the other app.
        handler.postDelayed({ if (window === view) drop() }, 1000)
    }

    private fun drop() {
        val view = window ?: return
        window = null
        getSystemService(WindowManager::class.java).removeViewImmediate(view)
    }

    override fun onInterrupt() {}

    override fun onDestroy() {
        handler.removeCallbacksAndMessages(null)
        drop()
        if (one === this) one = null
        super.onDestroy()
    }

    companion object {
        @SuppressLint("StaticFieldLeak") // Cleared when the service ends.
        private var one: CopyWatch? = null

        /** The time of the clip that was handled last, so that nothing is saved twice. */
        private var seen = -1L

        /** What Copyleaf itself puts on the clipboard isn't a new copy. */
        fun ownCopy() {
            one?.let { w -> w.handler.postDelayed({ seen = w.stamp() }, 50) }
        }

        fun on(context: Context): Boolean =
            context.getSystemService(AccessibilityManager::class.java)
                .getEnabledAccessibilityServiceList(AccessibilityServiceInfo.FEEDBACK_ALL_MASK)
                .any { it.resolveInfo.serviceInfo.packageName == context.packageName }

        fun stop() = one?.disableSelf()
    }
}

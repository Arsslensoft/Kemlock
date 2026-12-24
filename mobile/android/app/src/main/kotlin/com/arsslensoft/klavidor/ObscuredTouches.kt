package com.arsslensoft.klavidor

import android.app.Activity
import android.os.Build
import android.view.MotionEvent
import android.view.Window

/**
 * Keeps another app's window from taking the person's taps on Klavidor's screens (security audit
 * 2026-11-21, L9): an app allowed to draw over others could lay a screen of its own over the
 * vault, a mail app's approval, a fill or a passkey, and have the person tap through it. From
 * Android 12 the other apps' overlays are hidden while such a screen shows; on Android 10–11
 * (API 29–30), touches marked partially obscured (`FLAG_WINDOW_IS_PARTIALLY_OBSCURED`) are
 * dropped at the window callback because `filterTouchesWhenObscured` only drops fully obscured
 * touches there; on every version, fully obscured touches are dropped as well.
 */
object ObscuredTouches {
    /** `MotionEvent.FLAG_WINDOW_IS_OBSCURED`. */
    internal const val FLAG_OBSCURED = 0x00000001

    /** `MotionEvent.FLAG_WINDOW_IS_PARTIALLY_OBSCURED` (API 29+). */
    internal const val FLAG_PARTIALLY_OBSCURED = 0x00000002

    /** Whether [flags] marks a touch as fully or partially obscured by another window. */
    internal fun isObscured(flags: Int): Boolean = (flags and (FLAG_OBSCURED or FLAG_PARTIALLY_OBSCURED)) != 0

    /** For [activity], once its content is set. */
    fun refuse(activity: Activity) {
        val window = activity.window
        // On the decor view, every view of the window under it: a view group drops such a tap before its children see it
        window.decorView.filterTouchesWhenObscured = true
        // On API 29-30, filterTouchesWhenObscured does not drop FLAG_WINDOW_IS_PARTIALLY_OBSCURED touches.
        if (Build.VERSION.SDK_INT in Build.VERSION_CODES.Q..Build.VERSION_CODES.R) {
            val existing = window.callback
            if (existing != null && existing !is PartialObscuredFilter) {
                window.callback = PartialObscuredFilter(existing)
            }
        }
        // HIDE_OVERLAY_WINDOWS, in the manifest
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) window.setHideOverlayWindows(true)
    }

    private class PartialObscuredFilter(private val delegate: Window.Callback) : Window.Callback by delegate {
        override fun dispatchTouchEvent(event: MotionEvent?): Boolean {
            if (event != null && isObscured(event.flags)) return true
            return delegate.dispatchTouchEvent(event)
        }
    }
}

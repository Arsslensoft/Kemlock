package com.kemlock.app.clipboard

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.os.Build
import android.os.PersistableBundle

/**
 * Puts a secret on the clipboard marked sensitive and takes it off again, for the app's channel
 * ([ClipboardChannel]) and for the autofill screen that copies a login's linked code ([ClipClear]).
 */
object SecretClipboard {
    /** Copies [text] as a clip labelled [SecretClip.LABEL] with the sensitive mark; returns the token [clearIfOurs] wants. */
    fun copy(context: Context, text: String): String {
        val clip = ClipData.newPlainText(SecretClip.LABEL, text)
        clip.description.extras = PersistableBundle().apply { putBoolean(SecretClip.sensitiveExtra(Build.VERSION.SDK_INT), true) }
        val manager = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
        manager.setPrimaryClip(clip)
        val timestamp = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) manager.primaryClipDescription?.timestamp else null
        return SecretClip.token(Build.VERSION.SDK_INT, timestamp)
    }

    /** Clears the clipboard when it still holds the copy [token] names (see [SecretClip.shouldClear]). */
    fun clearIfOurs(context: Context, token: String) {
        val manager = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
        // Null in the background from Android 10: Android won't say what is there
        val description = manager.primaryClipDescription
        val timestamp = if (description != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) description.timestamp else null
        if (!SecretClip.shouldClear(token, readable = description != null, timestamp = timestamp)) return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) manager.clearPrimaryClip() else manager.setPrimaryClip(ClipData.newPlainText("", ""))
    }
}

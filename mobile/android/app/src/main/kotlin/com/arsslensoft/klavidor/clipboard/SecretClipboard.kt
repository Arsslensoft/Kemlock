package com.arsslensoft.klavidor.clipboard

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
    // The copies something else has since replaced, by token, as seen while the process could read the clipboard
    private val replaced = HashSet<String>()
    private val watching = HashMap<String, ClipboardManager.OnPrimaryClipChangedListener>()

    /** Copies [text] as a clip labelled [SecretClip.LABEL] with the sensitive mark; returns the token [clearIfOurs] wants. */
    fun copy(context: Context, text: String): String {
        val clip = ClipData.newPlainText(SecretClip.LABEL, text)
        clip.description.extras = PersistableBundle().apply { putBoolean(SecretClip.sensitiveExtra(Build.VERSION.SDK_INT), true) }
        val manager = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
        manager.setPrimaryClip(clip)
        val timestamp = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) manager.primaryClipDescription?.timestamp else null
        val token = SecretClip.token(Build.VERSION.SDK_INT, timestamp)
        if (token.isNotEmpty()) watch(manager, token)
        return token
    }

    /**
     * Notes when something else takes the clipboard over after the copy [token] names. Android only
     * tells a foreground app (and lets it read the clip) from version 10, so this sees the person copy
     * something else while Klavidor is on screen or its process is alive; once Klavidor is in the
     * background, a clip it can't read is cleared blind, as before ([SecretClip.shouldClear]).
     */
    private fun watch(manager: ClipboardManager, token: String) {
        val listener = object : ClipboardManager.OnPrimaryClipChangedListener {
            override fun onPrimaryClipChanged() {
                val description = manager.primaryClipDescription ?: return
                val timestamp = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) description.timestamp else null
                if (timestamp?.toString() == token) return
                synchronized(this@SecretClipboard) {
                    replaced.add(token)
                    watching.remove(token)
                }
                manager.removePrimaryClipChangedListener(this)
            }
        }
        synchronized(this) { watching[token] = listener }
        try {
            manager.addPrimaryClipChangedListener(listener)
        } catch (_: Exception) {
            synchronized(this) { watching.remove(token) }
        }
    }

    /** Clears the clipboard when it still holds the copy [token] names (see [SecretClip.shouldClear]). */
    fun clearIfOurs(context: Context, token: String) {
        val manager = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
        // Null in the background from Android 10: Android won't say what is there
        val description = manager.primaryClipDescription
        val timestamp = if (description != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) description.timestamp else null
        val gone: Boolean
        val listener: ClipboardManager.OnPrimaryClipChangedListener?
        synchronized(this) {
            gone = replaced.remove(token)
            listener = watching.remove(token)
        }
        listener?.let { manager.removePrimaryClipChangedListener(it) }
        if (!SecretClip.shouldClear(token, readable = description != null, timestamp = timestamp, replaced = gone)) return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) manager.clearPrimaryClip() else manager.setPrimaryClip(ClipData.newPlainText("", ""))
    }
}

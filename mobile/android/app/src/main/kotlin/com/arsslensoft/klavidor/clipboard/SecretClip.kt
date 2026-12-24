package com.arsslensoft.klavidor.clipboard

import android.content.ClipDescription
import android.os.Build

/** How Klavidor marks, names and clears its copies, in plain functions the JVM tests hold. */
object SecretClip {
    /** The clip's label, which some keyboards and clipboard managers show. */
    const val LABEL = "Klavidor"

    /** The name the sensitive mark had before Android 13 made it [ClipDescription.EXTRA_IS_SENSITIVE]. */
    const val OLD_SENSITIVE_EXTRA = "android.content.extra.IS_SENSITIVE"

    /**
     * The extra that marks a clip sensitive on [sdk]: the constant from Android 13, which hides the
     * copy confirmation's preview, and the same string before, which keyboards may honour.
     */
    fun sensitiveExtra(sdk: Int): String = if (sdk >= Build.VERSION_CODES.TIRAMISU) ClipDescription.EXTRA_IS_SENSITIVE else OLD_SENSITIVE_EXTRA

    /**
     * The token naming a copy: the timestamp its description got when it became the primary clip,
     * from Android 8. Before, or when the description can't be read, there is none, and the
     * clear is blind.
     */
    fun token(sdk: Int, timestamp: Long?): String = if (sdk >= Build.VERSION_CODES.O && timestamp != null) timestamp.toString() else ""

    /**
     * Whether `clearIfOurs` clears the clipboard. It leaves a clip it can read and that isn't the
     * copy [token] names, nor a copy that something else was seen to [replaced] meanwhile; it
     * clears Klavidor's own copy, and blindly, as before, only when Android won't say what is there
     * ([readable] false, as in the background from Android 10) and nothing was seen to replace
     * it, or there is no token. Android 10 and later give a background app no way to read the
     * clipboard, so a replacement made while Klavidor was not on screen can't be told apart.
     */
    fun shouldClear(token: String, readable: Boolean, timestamp: Long?, replaced: Boolean = false): Boolean {
        if (replaced) return false
        return !readable || token.isEmpty() || timestamp?.toString() == token
    }

    /** The seconds the native clear waits, from the app's delay: none (0) when the person's delay is off. */
    fun clearAfter(seconds: Int?): Int = if (seconds != null && seconds > 0) seconds else 0
}

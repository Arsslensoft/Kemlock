package com.arsslensoft.klavidor.clipboard

import android.content.Context
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * The app's side of `com.kemlock.app/clipboard` (lib/platform/secret_clipboard.dart): codes and
 * secrets go on the clipboard as a clip labelled [SecretClip.LABEL] that carries the sensitive
 * mark, so Android 13 and later show no preview of it and keyboards don't suggest it. Android
 * has no expiry for a clip, so the app's timer calls `clearIfOurs`, and the `seconds` of a copy
 * arm [ClipClear]'s alarm, which clears it when the process was killed before the timer fired. The channel is the process's
 * (`KemlockEngine`), on the application's [context], since that timer runs on after the main
 * screen is closed, as long as the engine does.
 */
class ClipboardChannel(private val context: Context, messenger: BinaryMessenger) : MethodChannel.MethodCallHandler {
    private val channel = MethodChannel(messenger, "com.kemlock.app/clipboard")

    init {
        channel.setMethodCallHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "copy" -> {
                    val text = call.argument<String>("text") ?: return result.error("failed", "Nothing to copy", null)
                    result.success(copy(text, call.argument<Int>("seconds")))
                }
                "clearIfOurs" -> {
                    clearIfOurs(call.argument<String>("token").orEmpty())
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        } catch (e: Exception) {
            result.error("failed", e.message, null)
        }
    }

    /**
     * Copies [text] and, when the app's delay gave [seconds], arms the native clear too: the app's
     * timer clears on the dot while the process lives, and the alarm clears when Android killed it first.
     */
    private fun copy(text: String, seconds: Int?): String {
        val token = SecretClipboard.copy(context, text)
        ClipClear.schedule(context, token, SecretClip.clearAfter(seconds))
        return token
    }

    private fun clearIfOurs(token: String) {
        ClipClear.cancel(context, token)
        SecretClipboard.clearIfOurs(context, token)
    }
}

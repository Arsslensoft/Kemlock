package com.kemlock.app.clipboard

import android.content.Context
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * The app's side of `com.kemlock.app/clipboard` (lib/platform/secret_clipboard.dart): codes and
 * secrets go on the clipboard as a clip labelled [SecretClip.LABEL] that carries the sensitive
 * mark, so Android 13 and later show no preview of it and keyboards don't suggest it. Android
 * has no expiry for a clip, so the app's timer calls `clearIfOurs`. The channel is the process's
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
                    result.success(copy(text))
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

    private fun copy(text: String): String = SecretClipboard.copy(context, text)

    private fun clearIfOurs(token: String) = SecretClipboard.clearIfOurs(context, token)
}

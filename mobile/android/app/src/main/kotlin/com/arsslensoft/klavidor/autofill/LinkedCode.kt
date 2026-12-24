package com.arsslensoft.klavidor.autofill

import android.content.Context
import android.os.Build
import androidx.annotation.RequiresApi
import com.arsslensoft.klavidor.clipboard.ClipClear
import com.arsslensoft.klavidor.clipboard.SecretClipboard

/**
 * Copies the one-time code linked to a login that was just filled, when the vault's Copy code
 * setting is on: the code goes on the clipboard marked sensitive, and off it after the vault's
 * delay ([ClipClear]).
 */
@RequiresApi(Build.VERSION_CODES.O)
object LinkedCode {
    /** Whether a code was copied. The code is never logged or kept. */
    fun copy(context: Context, login: LoginEntry, takes: VaultTakes?): Boolean {
        val totp = login.totp ?: return false
        if (takes?.copyCode == false) return false
        return try {
            val token = SecretClipboard.copy(context, Otp.code(totp, System.currentTimeMillis() / 1000))
            ClipClear.schedule(context, token, takes?.clearSeconds ?: 30)
            true
        } catch (_: Exception) {
            false
        }
    }
}

package com.kemlock.app.clipboard

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.Looper
import android.os.SystemClock

/**
 * Clears a copy after a while when no Dart timer can: the autofill screen copies a login's linked
 * code and closes at once, so the clear is the process's own handler (on the dot, while the process
 * lives) and an inexact alarm that [ClipClearReceiver] answers (when it was killed). Android sets
 * no expiry on a clip, and an alarm may be late; this is the same best effort as the app's timer.
 */
object ClipClear {
    private const val ACTION = "com.kemlock.app.clipboard.CLEAR"
    private const val EXTRA_TOKEN = "token"
    private val main = Handler(Looper.getMainLooper())

    fun schedule(context: Context, token: String, seconds: Int) {
        if (seconds <= 0) return
        val app = context.applicationContext
        main.postDelayed({ SecretClipboard.clearIfOurs(app, token) }, seconds * 1000L)
        try {
            val alarms = app.getSystemService(Context.ALARM_SERVICE) as AlarmManager
            val intent = Intent(app, ClipClearReceiver::class.java).setAction(ACTION).putExtra(EXTRA_TOKEN, token)
            val pending = PendingIntent.getBroadcast(app, token.hashCode(), intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
            // Inexact: needs no permission, and fires a little after the time
            alarms.set(AlarmManager.ELAPSED_REALTIME, SystemClock.elapsedRealtime() + seconds * 1000L + 2000L, pending)
        } catch (_: Exception) {
            // The handler stands as the only clear
        }
    }

    internal fun handle(context: Context, intent: Intent) {
        if (intent.action != ACTION) return
        SecretClipboard.clearIfOurs(context, intent.getStringExtra(EXTRA_TOKEN).orEmpty())
    }
}

/** The alarm [ClipClear] sets: clears the copy it names when still there. Not exported. */
class ClipClearReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) = ClipClear.handle(context, intent)
}

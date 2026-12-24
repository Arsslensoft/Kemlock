package com.arsslensoft.klavidor.clipboard

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.Looper
import android.os.SystemClock

/**
 * Clears a copy after a while when no Dart timer can, or when it may be killed first: the app's
 * copies ([ClipboardChannel]) arm it beside their timer, and the autofill screen copies a login's
 * linked code and closes at once, so the clear is the process's own handler (on the dot, while the process
 * lives) and an alarm that [ClipClearReceiver] answers (when it was killed): inexact, which needs no
 * permission, and allowed while the device dozes, which may still make it minutes late. Android sets
 * no expiry on a clip, and from Android 10 a background app can't read the clipboard, so a copy the
 * person replaced after Klavidor left the screen can't be told from its own and is cleared blind; one
 * they replaced while it could see is left alone ([SecretClipboard]). The same best effort as the app's timer.
 */
object ClipClear {
    private const val ACTION = "com.arsslensoft.klavidor.clipboard.CLEAR"
    private const val EXTRA_TOKEN = "token"
    private const val REQUEST_CODE = 0x4B43
    private val main = Handler(Looper.getMainLooper())

    // The clear the last copy is waiting for: only one clip is on the clipboard, so a newer copy replaces it
    private var pending: Pair<String, Runnable>? = null

    /**
     * Clears the copy [token] names after [seconds], in the handler and by alarm. A copy before it
     * loses its clear: it would otherwise clear blindly, from the background, the copy that came
     * after it. No [seconds] (never, or the person's delay is off) leaves the copy to stay.
     */
    @Synchronized
    fun schedule(context: Context, token: String, seconds: Int) {
        val app = context.applicationContext
        cancelPending(app)
        if (seconds <= 0) return
        val clear = Runnable {
            SecretClipboard.clearIfOurs(app, token)
            // Cleared on the dot: the alarm that follows would clear blind whatever was copied since
            cancel(app, token)
        }
        pending = token to clear
        main.postDelayed(clear, seconds * 1000L)
        try {
            val alarms = app.getSystemService(Context.ALARM_SERVICE) as AlarmManager
            // Inexact, so no permission; wakes the device and runs in Doze too, a little after the time
            alarms.setAndAllowWhileIdle(AlarmManager.ELAPSED_REALTIME_WAKEUP, SystemClock.elapsedRealtime() + seconds * 1000L + 2000L, alarmFor(app, token))
        } catch (_: Exception) {
            // The handler stands as the only clear
        }
    }

    /** Drops the clear that waits for the copy [token] names, once it was cleared some other way. */
    @Synchronized
    fun cancel(context: Context, token: String) {
        if (pending?.first == token) cancelPending(context.applicationContext)
    }

    private fun cancelPending(app: Context) {
        pending?.let { (_, clear) -> main.removeCallbacks(clear) }
        pending = null
        // Even with nothing pending: an alarm an earlier process set is still there, and is the same one
        try {
            val alarm = alarmFor(app, "")
            (app.getSystemService(Context.ALARM_SERVICE) as AlarmManager).cancel(alarm)
            alarm.cancel()
        } catch (_: Exception) {
            // Nothing to cancel
        }
    }

    /**
     * The one alarm of the clear: a single request code, so each [schedule] replaces the alarm before it,
     * also one a process that has died set, and [token] only rides in its extras.
     */
    private fun alarmFor(app: Context, token: String): PendingIntent {
        val intent = Intent(app, ClipClearReceiver::class.java).setAction(ACTION).putExtra(EXTRA_TOKEN, token)
        return PendingIntent.getBroadcast(app, REQUEST_CODE, intent, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
    }

    internal fun handle(context: Context, intent: Intent) {
        if (intent.action != ACTION) return
        val token = intent.getStringExtra(EXTRA_TOKEN).orEmpty()
        SecretClipboard.clearIfOurs(context, token)
        // Cleared: the process's own handler must not clear again, blind, whatever is copied by then
        cancel(context, token)
    }
}

/** The alarm [ClipClear] sets: clears the copy it names when still there. Not exported. */
class ClipClearReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) = ClipClear.handle(context, intent)
}
